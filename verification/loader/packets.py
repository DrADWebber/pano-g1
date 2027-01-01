# Copyright (c) 2026 A D Webber
# SPDX-License-Identifier: Apache-2.0
"""Network packets for testing the loader. The G1 is G1_IP and this computer is HOST_IP."""

import socket
import struct

G1_IP, HOST_IP, HOST_MAC = "10.0.0.2", "10.0.0.1", bytes.fromhex("020000000001")
BROADCAST = b"\xff" * 6
DISCOVER, OFFER, REQUEST, ACK, NAK = 1, 2, 3, 5, 6


def checksum(data):
    data += bytes(len(data) % 2)
    total = sum(struct.unpack(f">{len(data) // 2}H", data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def udp_frame(payload, src, dst, dst_mac, src_mac=HOST_MAC, *, bad_ip=False, bad_udp=False,
              no_checksum=False, proto=17, fragment=0x4000):
    """src and dst are (address, port)."""
    addresses = socket.inet_aton(src[0]) + socket.inet_aton(dst[0])
    udp = struct.pack(">HHHH", src[1], dst[1], 8 + len(payload), 0) + payload
    total = checksum(addresses + struct.pack(">HH", 17, len(udp)) + udp) or 0xFFFF
    if bad_udp:
        total = total - 1 or 0xFFFE
    udp = udp[:6] + struct.pack(">H", 0 if no_checksum else total) + udp[8:]
    return ip_frame(udp, proto, src[0], dst[0], dst_mac, src_mac, bad_ip, fragment)


def ip_frame(body, proto, src, dst, dst_mac, src_mac=HOST_MAC, bad=False, fragment=0x4000):
    header = struct.pack(">BBHHHBBH", 0x45, 0, 20 + len(body), 7, fragment, 64, proto, 0)
    header += socket.inet_aton(src) + socket.inet_aton(dst)
    header = header[:10] + struct.pack(">H", checksum(header) ^ bad) + header[12:]
    return dst_mac + src_mac + b"\x08\x00" + header + body


class Udp:
    """A UDP datagram from the G1. The checksums are checked."""

    def __init__(self, frame):
        ip = frame[14:]
        assert ip[0] == 0x45 and checksum(ip[:20]) == 0, "bad IP header from the G1"
        size = struct.unpack(">H", ip[2:4])[0]
        udp = ip[20:size]
        assert checksum(ip[12:20] + struct.pack(">HH", 17, len(udp)) + udp) == 0, "bad UDP checksum"
        self.dst_mac, self.src_mac = frame[:6], frame[6:12]
        self.src = (socket.inet_ntoa(ip[12:16]), struct.unpack(">H", udp[:2])[0])
        self.dst = (socket.inet_ntoa(ip[16:20]), struct.unpack(">H", udp[2:4])[0])
        self.payload = udp[8:]


def is_udp(frame):
    return len(frame) > 42 and frame[12:14] == b"\x08\x00" and frame[23] == 17


def dhcp_kind(message):
    return message[message.index(b"\x35\x01", 240) + 2]


def dhcp_answer(request, kind, *, ip=G1_IP, xid=None, server=True, lease=3600):
    body = (b"\x02\x01\x06\x00" + (xid or request[4:8]) + bytes(8) + socket.inet_aton(ip)
            + bytes(8) + request[28:44] + bytes(192) + b"\x63\x82\x53\x63"
            + bytes([0, 53, 1, kind]))
    if server:
        body += b"\x36\x04" + socket.inet_aton(HOST_IP)
    body += b"\x33\x04" + struct.pack(">I", lease) + b"\xff"
    return udp_frame(body, (HOST_IP, 67), ("255.255.255.255", 68), BROADCAST)
