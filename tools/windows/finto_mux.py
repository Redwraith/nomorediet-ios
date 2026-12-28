"""Finto servizio Apple sulla porta 27015: risponde a ListDevices con un iPhone "Network" o "USB" (primo argomento)."""
import plistlib
import socket
import struct
import sys

kind = sys.argv[1]
server = socket.create_server(("127.0.0.1", 27015))
while True:
    c, _ = server.accept()
    size = struct.unpack("<I", c.recv(4))[0]
    got = 4
    while got < size:
        got += len(c.recv(size - got))
    devices = [] if kind == "none" else [{"DeviceID": 1, "MessageType": "Attached",
                                          "Properties": {"ConnectionType": kind, "SerialNumber": "0000-PROVA", "NetworkAddress": bytes(9000)}}]
    body = plistlib.dumps({"DeviceList": devices})
    head = struct.pack("<IIII", 16 + len(body), 1, 8, 1)
    c.sendall(head)
    c.sendall(body)
    c.close()
