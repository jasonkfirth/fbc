''
'' FreeBASIC Windows package tests
'' File: windows-regex-package.bas
'' Purpose: Link and run the bundled PCRE and TRE libraries with default flags.
'' This smoke test uses the installed bindings and checks the loaded versions.
''

#include once "pcre.bi"
#include once "pcre16.bi"
#include once "pcre32.bi"
#include once "regex.bi"

#assert PCRE_MAJOR = 8 and PCRE_MINOR = 45

dim as const zstring ptr pcre_release = pcre_version()
dim as zstring ptr tre_release = tre_version()
if pcre_release = 0 orelse left(*pcre_release, 5) <> "8.45 " then end 1
if tre_release = 0 orelse instr(*tre_release, "0.9.0") = 0 then end 2

dim as long jit_enabled
if pcre_config(PCRE_CONFIG_JIT, @jit_enabled) <> 0 orelse jit_enabled <> 1 then end 13
if pcre16_config(PCRE_CONFIG_JIT, @jit_enabled) <> 0 orelse jit_enabled <> 1 then end 14
if pcre32_config(PCRE_CONFIG_JIT, @jit_enabled) <> 0 orelse jit_enabled <> 1 then end 15

dim as const zstring ptr error_text
dim as long error_offset
'' PCRE needs three vector entries for the complete match even with no captures.
dim as long offsets(0 to 2)
dim as pcre ptr code8 = pcre_compile("a", 0, @error_text, @error_offset, 0)
if code8 = 0 then end 3
dim as pcre_extra ptr study = pcre_study(code8, PCRE_STUDY_JIT_COMPILE, @error_text)
if study = 0 then
	pcre_free(code8)
	end 16
end if
'' The JIT fast path requires a stack. Use the bounds from PCRE's example.
dim as pcre_jit_stack ptr jit_stack = pcre_jit_stack_alloc(32 * 1024, 512 * 1024)
if jit_stack = 0 then
	pcre_free_study(study)
	pcre_free(code8)
	end 17
end if
dim as long result = pcre_jit_exec(code8, study, "a", 1, 0, 0, @offsets(0), 3, jit_stack)
pcre_jit_stack_free(jit_stack)
pcre_free_study(study)
pcre_free(code8)
if result <> 1 then end 4

dim as ushort text16(0 to 1) = {asc("a"), 0}
dim as pcre16 ptr code16 = pcre16_compile(@text16(0), 0, @error_text, @error_offset, 0)
if code16 = 0 then end 5
result = pcre16_exec(code16, 0, @text16(0), 1, 0, 0, @offsets(0), 3)
pcre16_free(code16)
if result <> 1 then end 6

dim as ulong text32(0 to 1) = {asc("a"), 0}
dim as pcre32 ptr code32 = pcre32_compile(@text32(0), 0, @error_text, @error_offset, 0)
if code32 = 0 then end 7
result = pcre32_exec(code32, 0, @text32(0), 1, 0, 0, @offsets(0), 3)
pcre32_free(code32)
if result <> 1 then end 8

dim as regex_t pattern
dim as regmatch_t match_pos
if regcomp(@pattern, "a", REG_EXTENDED) <> REG_OK then end 9
result = regexec(@pattern, "ba", 1, @match_pos, 0)
regfree(@pattern)
if result <> REG_OK orelse match_pos.rm_so <> 1 orelse match_pos.rm_eo <> 2 then end 10

'' A byte match past an embedded NUL exercises the length-aware TRE 0.9 API.
dim as string subject = "a" & chr(0) & "b"
if tre_regncompb(@pattern, "b", 1, REG_EXTENDED) <> REG_OK then end 11
result = tre_regnexecb(@pattern, strptr(subject), len(subject), 1, @match_pos, 0)
regfree(@pattern)
if result <> REG_OK orelse match_pos.rm_so <> 2 orelse match_pos.rm_eo <> 3 then end 12

print "REGEX_PACKAGE=PASS"

'' end of windows-regex-package.bas
