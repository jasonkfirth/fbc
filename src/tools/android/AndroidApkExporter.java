/*
    Project: FreeBASIC Android APK Template
    ---------------------------------------

    File: AndroidApkExporter.java

    Purpose:

        Replace the placeholder FreeBASIC program in an APK template with a
        compiled program and sign the exported APK with a device-local key.

    Responsibilities:

        - copy the NativeActivity template and replace its ABI libraries
        - create or load a signing key from AndroidKeyStore
        - sign the completed package with the bundled apksig library

    This file intentionally does NOT contain:

        - FreeBASIC compilation or C linking
        - Android storage permission prompts
        - application package or label editing
*/

package org.freebasic.android;

import android.content.Context;
import android.os.Build;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Log;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Method;
import java.math.BigInteger;
import java.nio.charset.StandardCharsets;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.PrivateKey;
import java.security.cert.X509Certificate;
import java.util.Calendar;
import java.util.Collections;
import java.util.Date;
import java.util.Enumeration;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

public final class AndroidApkExporter {
    private static final String LOG_TAG = "FreeBASIC";
    private static final String SIGNING_KEY_ALIAS = "freebasic-program-apk-v1";
    private static final int COPY_BUFFER_SIZE = 32768;
    private static final int ZIP_LOCAL_HEADER_SIZE = 30;
    private static final int APK_RESOURCE_ALIGNMENT = 4;
    private static final int ZIP_ALIGNMENT_EXTRA_ID = 0xd935;

    private AndroidApkExporter() {
    }

    public static int exportProgramApk(
            Context context,
            String templateAsset,
            String outputPath,
            String armLibrary,
            String arm64Library,
            String x86Library) {
        File temporaryDirectory = null;
        File outputFile = null;

        try {
            if (context == null || templateAsset == null || templateAsset.isEmpty() ||
                    outputPath == null || outputPath.isEmpty()) {
                throw new IllegalArgumentException("APK export received an empty path");
            }

            if (Build.VERSION.SDK_INT < 24) {
                throw new IllegalStateException("APK export requires Android 7.0 or newer");
            }

            Map<String, File> nativeLibraries = new HashMap<>();
            nativeLibraries.put("lib/armeabi-v7a/libfreebasicapp.so",
                    requireNativeLibrary(armLibrary, "ARMv7"));
            nativeLibraries.put("lib/arm64-v8a/libfreebasicapp.so",
                    requireNativeLibrary(arm64Library, "ARM64"));
            nativeLibraries.put("lib/x86_64/libfreebasicapp.so",
                    requireNativeLibrary(x86Library, "x86_64"));

            outputFile = new File(outputPath).getCanonicalFile();
            if (!outputFile.getName().toLowerCase().endsWith(".apk")) {
                throw new IllegalArgumentException("APK output filename must end in .apk");
            }
            File outputDirectory = outputFile.getParentFile();
            if (outputDirectory == null ||
                    (!outputDirectory.isDirectory() && !outputDirectory.mkdirs())) {
                throw new IllegalStateException("Could not create the APK output directory");
            }
            if (outputFile.exists()) {
                throw new IllegalStateException("The APK output file already exists");
            }

            temporaryDirectory = new File(context.getCacheDir(),
                    "apk-export-" + Long.toHexString(System.nanoTime()));
            if (!temporaryDirectory.mkdir()) {
                throw new IllegalStateException("Could not create temporary APK files");
            }

            File templateFile = new File(temporaryDirectory, "template.apk");
            File unsignedFile = new File(temporaryDirectory, "unsigned.apk");
            copyTemplateAsset(context, templateAsset, templateFile);
            writeUnsignedApk(templateFile, unsignedFile, nativeLibraries);
            signApk(unsignedFile, outputFile);

            if (!outputFile.isFile() || outputFile.length() == 0) {
                throw new IllegalStateException("APK signing did not create an output file");
            }

            Log.i(LOG_TAG, "Created FreeBASIC APK: " + outputFile.getAbsolutePath());
            File buildDirectory = nativeLibraries
                    .get("lib/armeabi-v7a/libfreebasicapp.so")
                    .getParentFile().getParentFile();
            deleteTree(buildDirectory);
            return 0;
        } catch (Throwable error) {
            if (outputFile != null && outputFile.isFile()) {
                outputFile.delete();
            }
            Log.e(LOG_TAG, "Could not export FreeBASIC APK", error);
            return 1;
        } finally {
            deleteTree(temporaryDirectory);
        }
    }

    private static File requireNativeLibrary(String path, String abi)
            throws Exception {
        if (path == null || path.isEmpty()) {
            throw new IllegalArgumentException("The " + abi + " program library path is empty");
        }
        File library = new File(path).getCanonicalFile();
        if (!library.isFile() || library.length() == 0) {
            throw new IllegalStateException("The " + abi + " program library is missing");
        }
        return library;
    }

    private static void copyTemplateAsset(Context context, String assetName,
            File destination) throws Exception {
        try (InputStream input = context.getAssets().open(assetName);
             OutputStream output = new FileOutputStream(destination)) {
            copyStream(input, output);
        }
    }

    private static void writeUnsignedApk(File templateFile, File unsignedFile,
            Map<String, File> nativeLibraries) throws Exception {
        Set<String> replaced = new HashSet<>();

        try (ZipFile template = new ZipFile(templateFile);
             CountingOutputStream archiveBytes = new CountingOutputStream(
                     new FileOutputStream(unsignedFile));
             ZipOutputStream output = new ZipOutputStream(archiveBytes)) {
            output.setLevel(1);
            Enumeration<? extends ZipEntry> entries = template.entries();
            while (entries.hasMoreElements()) {
                ZipEntry sourceEntry = entries.nextElement();
                String entryName = sourceEntry.getName();
                if (sourceEntry.isDirectory() || isSignatureEntry(entryName)) {
                    continue;
                }

                File nativeLibrary = nativeLibraries.get(entryName);
                ZipEntry outputEntry = new ZipEntry(entryName);
                boolean resourceTable = "resources.arsc".equals(entryName);
                int outputMethod = resourceTable
                        ? ZipEntry.STORED : sourceEntry.getMethod();
                outputEntry.setMethod(outputMethod);
                if (!resourceTable && sourceEntry.getTime() >= 0) {
                    outputEntry.setTime(sourceEntry.getTime());
                }
                if (outputMethod == ZipEntry.STORED) {
                    long entrySize = sourceEntry.getSize();
                    long entryCrc = sourceEntry.getCrc();
                    if (entrySize < 0 || entryCrc < 0) {
                        throw new IllegalStateException(
                                "APK template has an incomplete stored entry");
                    }
                    outputEntry.setSize(entrySize);
                    outputEntry.setCompressedSize(entrySize);
                    outputEntry.setCrc(entryCrc);
                }
                if (resourceTable) {
                    byte[] alignmentExtra = createAlignmentExtra(
                            archiveBytes.getByteCount(), entryName);
                    if (alignmentExtra.length > 0) {
                        outputEntry.setExtra(alignmentExtra);
                    }
                }
                output.putNextEntry(outputEntry);
                if (nativeLibrary != null) {
                    if (!replaced.add(entryName)) {
                        throw new IllegalStateException(
                                "APK template contains a duplicate ABI library");
                    }
                    try (InputStream input = new FileInputStream(nativeLibrary)) {
                        copyStream(input, output);
                    }
                } else {
                    try (InputStream input = template.getInputStream(sourceEntry)) {
                        copyStream(input, output);
                    }
                }
                output.closeEntry();
            }
        }

        if (replaced.size() != nativeLibraries.size()) {
            throw new IllegalStateException(
                    "APK template is missing a FreeBASIC ABI library");
        }
    }

    private static byte[] createAlignmentExtra(long entryOffset,
            String entryName) {
        /*
            APKs targeting Android 11 and later require resources.arsc to be
            stored and four-byte-aligned. ZipOutputStream does not preserve
            zipalign's local padding, so add the alignment extra field here.
        */
        int nameLength = entryName.getBytes(StandardCharsets.UTF_8).length;
        long dataOffset = entryOffset + ZIP_LOCAL_HEADER_SIZE + nameLength;
        int padding = (int)((APK_RESOURCE_ALIGNMENT -
                (dataOffset % APK_RESOURCE_ALIGNMENT)) % APK_RESOURCE_ALIGNMENT);
        if (padding == 0) {
            return new byte[0];
        }

        int extraDataLength = Integer.BYTES + padding;
        byte[] extra = new byte[2 * Short.BYTES + extraDataLength];
        extra[0] = (byte)(ZIP_ALIGNMENT_EXTRA_ID & 0xff);
        extra[1] = (byte)((ZIP_ALIGNMENT_EXTRA_ID >>> 8) & 0xff);
        extra[2] = (byte)(extraDataLength & 0xff);
        extra[3] = (byte)((extraDataLength >>> 8) & 0xff);
        extra[4] = (byte)APK_RESOURCE_ALIGNMENT;
        return extra;
    }

    private static boolean isSignatureEntry(String entryName) {
        String upperName = entryName.toUpperCase();
        if (!upperName.startsWith("META-INF/")) {
            return false;
        }
        return upperName.equals("META-INF/MANIFEST.MF") ||
                upperName.endsWith(".SF") || upperName.endsWith(".RSA") ||
                upperName.endsWith(".DSA") || upperName.endsWith(".EC");
    }

    private static void copyStream(InputStream input, OutputStream output)
            throws Exception {
        byte[] buffer = new byte[COPY_BUFFER_SIZE];
        int length;
        while ((length = input.read(buffer)) >= 0) {
            if (length > 0) {
                output.write(buffer, 0, length);
            }
        }
    }

    private static void signApk(File unsignedFile, File signedFile)
            throws Exception {
        KeyStore keyStore = KeyStore.getInstance("AndroidKeyStore");
        keyStore.load(null);
        if (!keyStore.containsAlias(SIGNING_KEY_ALIAS)) {
            createSigningKey();
            keyStore.load(null);
        }

        PrivateKey privateKey = (PrivateKey)keyStore.getKey(SIGNING_KEY_ALIAS, null);
        X509Certificate certificate = (X509Certificate)keyStore.getCertificate(
                SIGNING_KEY_ALIAS);
        if (privateKey == null || certificate == null) {
            throw new IllegalStateException("AndroidKeyStore did not return the APK key");
        }

        signApk(unsignedFile, signedFile, privateKey, certificate);
    }

    private static void signApk(File unsignedFile, File signedFile,
            PrivateKey privateKey, X509Certificate certificate)
            throws Exception {

        Class<?> signerConfigBuilderClass = Class.forName(
                "com.android.apksig.ApkSigner$SignerConfig$Builder");
        Constructor<?> signerConfigConstructor = signerConfigBuilderClass.getConstructor(
                String.class, java.security.PrivateKey.class, java.util.List.class);
        Object signerConfigBuilder = signerConfigConstructor.newInstance(
                SIGNING_KEY_ALIAS,
                privateKey,
                Collections.singletonList(certificate));
        Object signerConfig = signerConfigBuilderClass.getMethod("build")
                .invoke(signerConfigBuilder);

        Class<?> signerBuilderClass = Class.forName(
                "com.android.apksig.ApkSigner$Builder");
        Constructor<?> signerConstructor = signerBuilderClass.getConstructor(
                java.util.List.class);
        Object signerBuilder = signerConstructor.newInstance(
                Collections.singletonList(signerConfig));
        callBuilder(signerBuilderClass, signerBuilder, "setInputApk",
                new Class<?>[] {File.class}, unsignedFile);
        callBuilder(signerBuilderClass, signerBuilder, "setOutputApk",
                new Class<?>[] {File.class}, signedFile);
        callBuilder(signerBuilderClass, signerBuilder, "setMinSdkVersion",
                new Class<?>[] {Integer.TYPE}, Integer.valueOf(24));
        callBuilder(signerBuilderClass, signerBuilder, "setV1SigningEnabled",
                new Class<?>[] {Boolean.TYPE}, Boolean.TRUE);
        callBuilder(signerBuilderClass, signerBuilder, "setV2SigningEnabled",
                new Class<?>[] {Boolean.TYPE}, Boolean.TRUE);
        callBuilder(signerBuilderClass, signerBuilder, "setV3SigningEnabled",
                new Class<?>[] {Boolean.TYPE}, Boolean.TRUE);
        callBuilder(signerBuilderClass, signerBuilder, "setDebuggableApkPermitted",
                new Class<?>[] {Boolean.TYPE}, Boolean.TRUE);
        Object signer = signerBuilderClass.getMethod("build").invoke(signerBuilder);
        signer.getClass().getMethod("sign").invoke(signer);
    }

    private static void callBuilder(Class<?> builderClass, Object builder,
            String methodName, Class<?>[] parameterTypes, Object value)
            throws Exception {
        Method method = builderClass.getMethod(methodName, parameterTypes);
        method.invoke(builder, value);
    }

    private static void createSigningKey() throws Exception {
        Calendar start = Calendar.getInstance();
        Calendar end = Calendar.getInstance();
        end.add(Calendar.YEAR, 25);

        KeyPairGenerator generator = KeyPairGenerator.getInstance(
                KeyProperties.KEY_ALGORITHM_RSA, "AndroidKeyStore");
        KeyGenParameterSpec parameters = new KeyGenParameterSpec.Builder(
                SIGNING_KEY_ALIAS,
                KeyProperties.PURPOSE_SIGN | KeyProperties.PURPOSE_VERIFY)
                .setKeySize(2048)
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
                .setCertificateSubject(new javax.security.auth.x500.X500Principal(
                        "CN=FreeBASIC local APK"))
                .setCertificateSerialNumber(BigInteger.ONE)
                .setCertificateNotBefore(start.getTime())
                .setCertificateNotAfter(end.getTime())
                .build();
        generator.initialize(parameters);
        generator.generateKeyPair();
        Log.i(LOG_TAG, "Created the device-local APK signing key");
    }

    private static void deleteTree(File path) {
        if (path == null || !path.exists()) {
            return;
        }
        if (path.isDirectory()) {
            File[] children = path.listFiles();
            if (children != null) {
                for (File child : children) {
                    deleteTree(child);
                }
            }
        }
        path.delete();
    }

    private static final class CountingOutputStream extends OutputStream {
        private final OutputStream output;
        private long byteCount;

        CountingOutputStream(OutputStream output) {
            this.output = output;
            this.byteCount = 0;
        }

        long getByteCount() {
            return byteCount;
        }

        @Override
        public void write(int value) throws java.io.IOException {
            output.write(value);
            byteCount++;
        }

        @Override
        public void write(byte[] buffer, int offset, int length)
                throws java.io.IOException {
            output.write(buffer, offset, length);
            byteCount += length;
        }

        @Override
        public void flush() throws java.io.IOException {
            output.flush();
        }

        @Override
        public void close() throws java.io.IOException {
            output.close();
        }
    }
}

/* end of AndroidApkExporter.java */
