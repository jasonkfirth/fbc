'' Project: FreeBASIC CRT bindings
'' File: crt/netdb.bi
'' Select platform socket layouts and C declarations for BASIC clients.
'' Network operations and connection management belong to the caller.
'' netdb -- header translated with help of SWIG FB wrapper
''
'' NOTICE: This file is part of the FreeBASIC Compiler package and can't
''         be included in other distributions without authorization.
''
''
#ifndef __crt_netdb_bi__
#define __crt_netdb_bi__

#include once "crt/netinet/in.bi"
#include once "crt/stdint.bi"

#if defined(__FB_LINUX__) or defined(__FB_ANDROID__)
#include once "crt/linux/netdb.bi"
#elseif defined(__FB_NUTTX__)
#include once "crt/nuttx/netdb.bi"
#elseif defined(__FB_CYGWIN__)
#include once "crt/linux/netdb.bi"
#elseif defined(__FB_DRAGONFLY__)
#include once "crt/dragonfly/netdb.bi"
#elseif defined(__FB_OPENBSD__)
#include once "crt/openbsd/netdb.bi"
#elseif defined(__FB_NETBSD__)
#include once "crt/netbsd/netdb.bi"
#elseif defined(__FB_DARWIN__)
#include once "crt/darwin/netdb.bi"
#else
#error Unsupported platform
#endif

#define _PATH_HEQUIV "/etc/hosts.equiv"
#define _PATH_HOSTS "/etc/hosts"
#define _PATH_NETWORKS "/etc/networks"
#if not defined(__FB_DARWIN__)
#define _PATH_NSSWITCH_CONF "/etc/nsswitch.conf"
#endif
#define _PATH_PROTOCOLS "/etc/protocols"
#define _PATH_SERVICES "/etc/services"

#if defined(__FB_ANDROID__)
#define h_errno *__get_h_errno()
#elseif defined(__FB_CYGWIN__)
extern h_errno alias "h_errno" as long
#elseif defined(__FB_NUTTX__)
extern h_errno alias "h_errno" as long
#elseif defined(__FB_OPENBSD__) or defined(__FB_DARWIN__)
extern h_errno alias "h_errno" as long
#elseif defined(__FB_DRAGONFLY__) or defined(__FB_NETBSD__)
#define h_errno *__h_errno()
#else
#define h_errno *__h_errno_location()
#endif

#define NETDB_INTERNAL -1
#define NETDB_SUCCESS 0
#define HOST_NOT_FOUND 1
#define TRY_AGAIN 2
#define NO_RECOVERY 3
#define NO_DATA 4
#define NO_ADDRESS 4
#define SCOPE_DELIMITER asc( "%" )

type hostent
	h_name as zstring ptr
	h_aliases as zstring ptr ptr
	h_addrtype as long
	h_length as long
	h_addr_list as zstring ptr ptr
end type

type servent
	s_name as zstring ptr
	s_aliases as zstring ptr ptr
	s_port as long
	s_proto as zstring ptr
end type

type protoent
	p_name as zstring ptr
	p_aliases as zstring ptr ptr
	p_proto as long
end type

type addrinfo
	ai_flags as long
	ai_family as long
	ai_socktype as long
	ai_protocol as long
	ai_addrlen as socklen_t
	'' Bionic follows the BSD order. Reading the glibc layout would
	'' interpret the optional canonical name as a socket address.
#if defined(__FB_ANDROID__) or defined(__FB_DRAGONFLY__) or defined(__FB_NETBSD__) or defined(__FB_DARWIN__)
	ai_canonname as zstring ptr
	ai_addr as sockaddr ptr
#else
	ai_addr as sockaddr ptr
	ai_canonname as zstring ptr
#endif
	ai_next as addrinfo ptr
end type

#if defined(__FB_NUTTX__)
const AI_PASSIVE = 1 shl 0
const AI_CANONNAME = 1 shl 1
const AI_NUMERICHOST = 1 shl 2
const AI_NUMERICSERV = 1 shl 3
const AI_V4MAPPED = 1 shl 4
const AI_ALL = 1 shl 5
const AI_ADDRCONFIG = 1 shl 6
#define EAI_AGAIN 1
#define EAI_BADFLAGS 2
#define EAI_FAIL 3
#define EAI_FAMILY 4
#define EAI_MEMORY 5
#define EAI_NONAME 6
#define EAI_SERVICE 7
#define EAI_SOCKTYPE 8
#define EAI_SYSTEM 9
#define EAI_OVERFLOW 10
#elseif defined(__FB_DARWIN__)
const AI_PASSIVE = &h0001
const AI_CANONNAME = &h0002
const AI_NUMERICHOST = &h0004
const AI_ALL = &h0100
const AI_ADDRCONFIG = &h0400
const AI_V4MAPPED = &h0800
const AI_NUMERICSERV = &h1000
#define EAI_ADDRFAMILY 1
#define EAI_AGAIN 2
#define EAI_BADFLAGS 3
#define EAI_FAIL 4
#define EAI_FAMILY 5
#define EAI_MEMORY 6
#define EAI_NODATA 7
#define EAI_NONAME 8
#define EAI_SERVICE 9
#define EAI_SOCKTYPE 10
#define EAI_SYSTEM 11
#define EAI_BADHINTS 12
#define EAI_PROTOCOL 13
#define EAI_OVERFLOW 14
#elseif defined(__FB_ANDROID__) or defined(__FB_CYGWIN__) or defined(__FB_DRAGONFLY__) or defined(__FB_NETBSD__)
const AI_PASSIVE = &h0001
const AI_CANONNAME = &h0002
const AI_NUMERICHOST = &h0004
const AI_NUMERICSERV = &h0008
const AI_ALL = &h0100
const AI_ADDRCONFIG = &h0400
const AI_V4MAPPED = &h0800
#define EAI_ADDRFAMILY 1
#define EAI_AGAIN 2
#define EAI_BADFLAGS 3
#define EAI_FAIL 4
#define EAI_FAMILY 5
#define EAI_MEMORY 6
#define EAI_NODATA 7
#define EAI_NONAME 8
#define EAI_SERVICE 9
#define EAI_SOCKTYPE 10
#define EAI_SYSTEM 11
#define EAI_BADHINTS 12
#define EAI_PROTOCOL 13
#define EAI_OVERFLOW 14
#elseif defined(__FB_OPENBSD__)
const AI_PASSIVE = &h0001
const AI_CANONNAME = &h0002
const AI_NUMERICHOST = &h0004
const AI_NUMERICSERV = &h0010
#define EAI_BADFLAGS -1
#define EAI_NONAME -2
#define EAI_AGAIN -3
#define EAI_FAIL -4
#define EAI_NODATA -5
#define EAI_FAMILY -6
#define EAI_SOCKTYPE -7
#define EAI_SERVICE -8
#define EAI_ADDRFAMILY -9
#define EAI_MEMORY -10
#define EAI_SYSTEM -11
#define EAI_BADHINTS -12
#define EAI_PROTOCOL -13
#define EAI_OVERFLOW -14
#else
const AI_PASSIVE = &h0001
const AI_CANONNAME = &h0002
const AI_NUMERICHOST = &h0004
const AI_V4MAPPED = &h0008
const AI_ALL = &h0010
const AI_ADDRCONFIG = &h0020
const AI_NUMERICSERV = &h0400
#define EAI_BADFLAGS -1
#define EAI_NONAME -2
#define EAI_AGAIN -3
#define EAI_FAIL -4
#define EAI_NODATA -5
#define EAI_FAMILY -6
#define EAI_SOCKTYPE -7
#define EAI_SERVICE -8
#define EAI_ADDRFAMILY -9
#define EAI_MEMORY -10
#define EAI_SYSTEM -11
#define EAI_OVERFLOW -12
#endif

#if defined(__FB_OPENBSD__)
#define NI_MAXHOST 256
#elseif defined(__FB_NUTTX__)
#define NI_MAXHOST INET6_ADDRSTRLEN
#else
#define NI_MAXHOST 1025
#endif
#if defined(__FB_NUTTX__)
#define NI_MAXSERV 16
#else
#define NI_MAXSERV 32
#endif
#if defined(__FB_NUTTX__)
#define NI_NOFQDN 1
#define NI_NUMERICHOST 2
#define NI_NAMEREQD 4
#define NI_NUMERICSERV 8
#define NI_NUMERICSCOPE 16
#define NI_DGRAM 32
#elseif defined(__FB_ANDROID__) or defined(__FB_CYGWIN__) or defined(__FB_DRAGONFLY__) or defined(__FB_NETBSD__) or defined(__FB_DARWIN__)
#define NI_NOFQDN 1
#define NI_NUMERICHOST 2
#define NI_NAMEREQD 4
#define NI_NUMERICSERV 8
#define NI_DGRAM 16
#if defined(__FB_ANDROID__)
#define NI_WITHSCOPEID 32
#elseif defined(__FB_DARWIN__)
#define NI_WITHSCOPEID 32
#define NI_NUMERICSCOPE 256
#endif
#else
#define NI_NUMERICHOST 1
#define NI_NUMERICSERV 2
#define NI_NOFQDN 4
#define NI_NAMEREQD 8
#define NI_DGRAM 16
#endif

extern "c"

#if defined(__FB_ANDROID__)
'' Bionic exposes a thread-local resolver error through this accessor.
'' Keep the legacy lookup declarations to the API 9 header set.
declare function __get_h_errno () as long ptr
declare sub herror (byval __str as zstring ptr)
declare function hstrerror (byval __err_num as long) as zstring ptr
declare function gethostent () as hostent ptr
declare function gethostbyaddr (byval __addr as any ptr, byval __len as __socklen_t, byval __type as long) as hostent ptr
declare function gethostbyname (byval __name as zstring ptr) as hostent ptr
declare function gethostbyname2 (byval __name as zstring ptr, byval __af as long) as hostent ptr
declare function gethostbyname_r (byval __name as zstring ptr, byval __result_buf as hostent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as hostent ptr ptr, byval __h_errnop as long ptr) as long
declare function getnetbyaddr (byval __net as uint32_t, byval __type as long) as netent ptr
declare function getnetbyname (byval __name as zstring ptr) as netent ptr
declare sub endservent ()
declare function getservent () as servent ptr
declare function getservbyname (byval __name as zstring ptr, byval __proto as zstring ptr) as servent ptr
declare function getservbyport (byval __port as long, byval __proto as zstring ptr) as servent ptr
declare function getprotobyname (byval __name as zstring ptr) as protoent ptr
declare function getprotobynumber (byval __proto as long) as protoent ptr
#else
#if defined(__FB_NUTTX__)
'' h_errno is an exported data symbol on NuttX.
#elseif defined(__FB_DARWIN__)
'' h_errno is an exported data symbol on Darwin.
#elseif defined(__FB_DRAGONFLY__) or defined(__FB_NETBSD__)
declare function __h_errno () as long ptr
#else
declare function __h_errno_location () as long ptr
#endif
declare sub herror (byval __str as zstring ptr)
declare function hstrerror (byval __err_num as long) as zstring ptr
declare sub sethostent (byval __stay_open as long)
declare sub endhostent ()
declare function gethostent () as hostent ptr
declare function gethostbyaddr (byval __addr as any ptr, byval __len as __socklen_t, byval __type as long) as hostent ptr
declare function gethostbyname (byval __name as zstring ptr) as hostent ptr
declare function gethostbyname2 (byval __name as zstring ptr, byval __af as long) as hostent ptr
#if not defined(__FB_DARWIN__)
declare function gethostent_r (byval __result_buf as hostent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as hostent ptr ptr, byval __h_errnop as long ptr) as long
declare function gethostbyaddr_r (byval __addr as any ptr, byval __len as __socklen_t, byval __type as long, byval __result_buf as hostent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as hostent ptr ptr, byval __h_errnop as long ptr) as long
declare function gethostbyname_r (byval __name as zstring ptr, byval __result_buf as hostent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as hostent ptr ptr, byval __h_errnop as long ptr) as long
declare function gethostbyname2_r (byval __name as zstring ptr, byval __af as long, byval __result_buf as hostent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as hostent ptr ptr, byval __h_errnop as long ptr) as long
#endif
declare sub setnetent (byval __stay_open as long)
declare sub endnetent ()
declare function getnetent () as netent ptr
declare function getnetbyaddr (byval __net as uint32_t, byval __type as long) as netent ptr
declare function getnetbyname (byval __name as zstring ptr) as netent ptr
#if not defined(__FB_DARWIN__)
declare function getnetent_r (byval __result_buf as netent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as netent ptr ptr, byval __h_errnop as long ptr) as long
declare function getnetbyaddr_r (byval __net as uint32_t, byval __type as long, byval __result_buf as netent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as netent ptr ptr, byval __h_errnop as long ptr) as long
declare function getnetbyname_r (byval __name as zstring ptr, byval __result_buf as netent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as netent ptr ptr, byval __h_errnop as long ptr) as long
#endif
declare sub setservent (byval __stay_open as long)
declare sub endservent ()
declare function getservent () as servent ptr
declare function getservbyname (byval __name as zstring ptr, byval __proto as zstring ptr) as servent ptr
declare function getservbyport (byval __port as long, byval __proto as zstring ptr) as servent ptr
#if not defined(__FB_DARWIN__)
declare function getservent_r (byval __result_buf as servent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as servent ptr ptr) as long
declare function getservbyname_r (byval __name as zstring ptr, byval __proto as zstring ptr, byval __result_buf as servent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as servent ptr ptr) as long
declare function getservbyport_r (byval __port as long, byval __proto as zstring ptr, byval __result_buf as servent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as servent ptr ptr) as long
#endif
declare sub setprotoent (byval __stay_open as long)
declare sub endprotoent ()
declare function getprotoent () as protoent ptr
declare function getprotobyname (byval __name as zstring ptr) as protoent ptr
declare function getprotobynumber (byval __proto as long) as protoent ptr
#if not defined(__FB_DARWIN__)
declare function getprotoent_r (byval __result_buf as protoent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as protoent ptr ptr) as long
declare function getprotobyname_r (byval __name as zstring ptr, byval __result_buf as protoent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as protoent ptr ptr) as long
declare function getprotobynumber_r (byval __proto as long, byval __result_buf as protoent ptr, byval __buf as zstring ptr, byval __buflen as size_t, byval __result as protoent ptr ptr) as long
#endif
#if defined(__FB_DARWIN__)
declare sub setnetgrent (byval __netgroup as zstring ptr)
#else
declare function setnetgrent (byval __netgroup as zstring ptr) as long
#endif
declare sub endnetgrent ()
declare function getnetgrent (byval __hostp as byte ptr ptr, byval __userp as byte ptr ptr, byval __domainp as byte ptr ptr) as long
declare function innetgr (byval __netgroup as zstring ptr, byval __host as zstring ptr, byval __user as zstring ptr, byval domain as zstring ptr) as long
#if not defined(__FB_DARWIN__)
declare function getnetgrent_r (byval __hostp as byte ptr ptr, byval __userp as byte ptr ptr, byval __domainp as byte ptr ptr, byval __buffer as zstring ptr, byval __buflen as size_t) as long
#endif
#if defined(__FB_DARWIN__)
declare function rcmd (byval __ahost as byte ptr ptr, byval __rport as long, byval __locuser as zstring ptr, byval __remuser as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr) as long
declare function rcmd_af (byval __ahost as byte ptr ptr, byval __rport as long, byval __locuser as zstring ptr, byval __remuser as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr, byval __af as long) as long
declare function ruserok (byval __rhost as zstring ptr, byval __suser as long, byval __remuser as zstring ptr, byval __locuser as zstring ptr) as long
declare function rresvport (byval __alport as long ptr) as long
declare function rresvport_af (byval __alport as long ptr, byval __af as long) as long
#else
declare function rcmd (byval __ahost as byte ptr ptr, byval __rport as ushort, byval __locuser as zstring ptr, byval __remuser as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr) as long
declare function rcmd_af (byval __ahost as byte ptr ptr, byval __rport as ushort, byval __locuser as zstring ptr, byval __remuser as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr, byval __af as sa_family_t) as long
declare function rexec (byval __ahost as byte ptr ptr, byval __rport as long, byval __name as zstring ptr, byval __pass as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr) as long
declare function rexec_af (byval __ahost as byte ptr ptr, byval __rport as long, byval __name as zstring ptr, byval __pass as zstring ptr, byval __cmd as zstring ptr, byval __fd2p as long ptr, byval __af as sa_family_t) as long
declare function ruserok (byval __rhost as zstring ptr, byval __suser as long, byval __remuser as zstring ptr, byval __locuser as zstring ptr) as long
declare function ruserok_af (byval __rhost as zstring ptr, byval __suser as long, byval __remuser as zstring ptr, byval __locuser as zstring ptr, byval __af as sa_family_t) as long
declare function rresvport (byval __alport as long ptr) as long
declare function rresvport_af (byval __alport as long ptr, byval __af as sa_family_t) as long
#endif
#endif
declare function getaddrinfo (byval __name as const zstring ptr, byval __service as const zstring ptr, byval __req as const addrinfo ptr, byval __pai as addrinfo ptr ptr) as long
declare sub freeaddrinfo (byval __ai as addrinfo ptr)
declare function gai_strerror (byval __ecode as long) as zstring ptr
#if defined(__FB_ANDROID__)
'' On 64-bit Android the host and service capacities are size_t, while
'' the address length remains the 32-bit socklen_t.
declare function getnameinfo (byval __sa as const sockaddr ptr, byval __salen as socklen_t, byval __host as zstring ptr, byval __hostlen as size_t, byval __serv as zstring ptr, byval __servlen as size_t, byval __flags as long) as long
#else
declare function getnameinfo (byval __sa as const sockaddr ptr, byval __salen as socklen_t, byval __host as zstring ptr, byval __hostlen as socklen_t, byval __serv as zstring ptr, byval __servlen as socklen_t, byval __flags as long) as long
#endif

end extern

#endif

'' end of crt/netdb.bi
