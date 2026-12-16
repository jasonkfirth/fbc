'' Project: FreeBASIC Android CRT tests
'' File: resolver.bas
'' Purpose: Check bionic address layout and host/network byte order.
'' Responsibilities: Exercise the C ABI with numeric loopback addresses.
'' No DNS server, network connection or listening socket is required.

#include once "crt/netdb.bi"

dim as addrinfo hints
dim as addrinfo ptr addresses
dim as zstring * 32 hostText
dim as zstring * 16 portText
dim as integer status

if htons( &h1234 ) <> &h3412 then end 1
if ntohs( &hff00 ) <> &hff then end 2
if htonl( &h89abcdefu ) <> &hefcdab89u then end 3
if ntohl( &h0100007fu ) <> &h7f000001u then end 4
hints.ai_family = AF_INET
hints.ai_socktype = SOCK_STREAM
hints.ai_flags = AI_NUMERICHOST or AI_NUMERICSERV
if getaddrinfo( "127.0.0.1", "12345", @hints, @addresses ) <> 0 then end 5
if addresses = 0 then end 6

'' On bionic ai_canonname precedes ai_addr. A reversed pair often gives
'' a null address here because AI_CANONNAME was not requested.
if addresses->ai_addr = 0 or addresses->ai_addrlen <> sizeof(sockaddr_in) then
	status = 7
elseif getnameinfo( addresses->ai_addr, addresses->ai_addrlen, _
	@hostText, sizeof(hostText), @portText, sizeof(portText), _
	NI_NUMERICHOST or NI_NUMERICSERV ) <> 0 then
	status = 8
elseif hostText <> "127.0.0.1" or portText <> "12345" then
	status = 9
end if
freeaddrinfo( addresses )
if status then end status
print "ANDROID_RESOLVER=PASS"

'' end of resolver.bas
