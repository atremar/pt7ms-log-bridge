#!/usr/bin/env python3
"""UDP test sender for the PT7MS Bridge (docs/test-cases.md, Phase 7).

Builds the wire formats the Bridge's UDP listeners accept and sends them
to a local listener. The packet templates mirror real RUMlogNG datagrams
structurally byte-for-byte (reference: the raw archives
`~/Documents/PT7MSbridge/archive/udp-n1mm/` and `.../archive/udp-in/`):

- n1mm:     N1MM ContactInfo XML (port 12060) — individual fields, band as
            the meter number derived from the frequency ("14" for 14.23 MHz),
            txfreq as the frequency digits without the dot ("14.23000" →
            "1423000", exactly as RUMlogNG sends it).
- envelope: QsoLoggedInfoAdif XML (port 2333) — an HTML-escaped ADIF
            payload inside <ADIF>.
- adif:     raw ADIF text (port 2333).

Test cases (Phase 7):
- TC1: --format n1mm --call '<script>' --escape
- TC2: --format n1mm --call 'F/HB9HID'
- TC3: --malformed missing-fields|truncated (n1mm),
       bad-length (adif/envelope), empty (any)
- TC4: --count 2, then a --qth edit variant

All calls are synthetic (TEST… / HB9HID as the known live-quirk case).
"""

import argparse
import socket
import sys
import time
from datetime import datetime, timezone

N1MM_DEFAULT_PORT = 12060
ADIF_DEFAULT_PORT = 2333


def escape_xml(text: str) -> str:
    """HTML-escape like RUMlogNG does (& first, then < and >)."""
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def adif_field(tag: str, value: str) -> str:
    """One length-prefixed ADIF field; the length is the byte length."""
    raw = value.encode("utf-8")
    return f"<{tag}:{len(raw)}>{value}"


def build_adif_payload(args) -> str:
    """The ADIF record shared by the adif and envelope formats."""
    fields = [
        adif_field("call", args.call),
        adif_field("qso_date", args.qso_date),
        adif_field("time_on", args.time_on),
        adif_field("qso_date_off", args.qso_date),
        adif_field("time_off", args.time_on),
        adif_field("band", args.band),
        adif_field("freq", args.freq),
        adif_field("mode", args.mode),
        adif_field("rst_sent", "59"),
        adif_field("rst_rcvd", "59"),
        adif_field("station_callsign", args.station),
    ]
    if args.qth:
        fields.append(adif_field("qth", args.qth))
    return " ".join(fields) + " <eor>"


def build_n1mm(args) -> bytes:
    """N1MM ContactInfo XML — field order and shapes mirror the archive."""
    freq = args.freq
    meter_band = str(int(float(freq)))  # "14.23000" → "14"
    txfreq = freq.replace(".", "")      # "14.23000" → "1423000"
    call = escape_xml(args.call) if args.escape else args.call
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        "<contactinfo>\n"
        "    <contestname>Rag Chewing</contestname>\n"
        f"    <timestamp>{args.qso_date[0:4]}-{args.qso_date[4:6]}-{args.qso_date[6:8]}"
        f" {args.time_on[0:2]}:{args.time_on[2:4]}:{args.time_on[4:6]}</timestamp>\n"
        f"    <mycall>{escape_xml(args.station)}</mycall>\n"
        f"    <band>{meter_band}</band>\n"
        f"    <txfreq>{txfreq}</txfreq>\n"
        f"    <mode>{args.mode}</mode>\n"
        f"    <call>{call}</call>\n"
        f"    <countryprefix>HB</countryprefix>\n"
        f"    <wpxprefix>HB9</wpxprefix>\n"
        f"    <continent>Eu</continent>\n"
        f"    <snt>59</snt>\n"
        f"    <rcv>59</rcv>\n"
        f"    <gridsquare></gridsquare>\n"
        f"    <my_gridsquare>HI06RG41</my_gridsquare>\n"
        f"    <comment></comment>\n"
        f"    <qth>{escape_xml(args.qth)}</qth>\n"
        f"    <name></name>\n"
        f"    <power>High Power</power>\n"
        f"    <zone>14</zone>\n"
        f"    <IsOriginal>YES</IsOriginal>\n"
        f"    <StationName>udp-sender</StationName>\n"
        f"    <dxcc>287</dxcc>\n"
        "</contactinfo>\n"
    ).encode("utf-8")


def build_envelope(args) -> bytes:
    """QsoLoggedInfoAdif XML — the ADIF payload HTML-escaped inside <ADIF>."""
    payload = escape_xml(build_adif_payload(args))
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        "<QsoLoggedInfoAdif>\n"
        "    <AppVersion>RUMlogNG 6.6.2</AppVersion>\n"
        f"    <ADIF>{payload}</ADIF>\n"
        "</QsoLoggedInfoAdif>\n"
    ).encode("utf-8")


def build_contactdelete(args) -> bytes:
    """The old-contact half of the RUMlogNG edit wire: call + timestamp of
    the contact being replaced (the engine matches call + exact contact
    time, GUID best-effort)."""
    timestamp = (f"{args.qso_date[0:4]}-{args.qso_date[4:6]}-{args.qso_date[6:8]}"
                 f" {args.time_on[0:2]}:{args.time_on[2:4]}:{args.time_on[4:6]}")
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        "<contactdelete>\n"
        f"    <call>{escape_xml(args.call)}</call>\n"
        f"    <timestamp>{timestamp}</timestamp>\n"
        "</contactdelete>\n"
    ).encode("utf-8")


CONTACTREPLACE_ANNOUNCEMENT = (
    '<?xml version="1.0" encoding="UTF-8"?>\n'
    "<contactreplace>YES</contactreplace>\n"
).encode("utf-8")


def build_flat_replacement(args) -> bytes:
    """The edited contact: a <contactreplace> root carrying the same
    element names as contactinfo (RUMlogNG's flat replacement form). The
    engine matches it against the known entry (call + contact time) and
    applies the edited values."""
    packet = build_n1mm(args)
    return packet.replace(b"<contactinfo>", b"<contactreplace>").replace(
        b"</contactinfo>", b"</contactreplace>")


def build_adif(args) -> bytes:
    """Raw ADIF text."""
    return build_adif_payload(args).encode("utf-8")


def build_malformed(args, packet: bytes) -> bytes:
    """Deliberately broken packets (TC3). The variants are format-bound:
    missing-fields/truncated shape the n1mm XML, bad-length corrupts an
    ADIF length prefix (adif/envelope), empty works for every format."""
    kind = args.malformed
    if kind == "empty":
        return b""
    if kind == "missing-fields":
        if args.format != "n1mm":
            sys.exit("malformed missing-fields applies to --format n1mm")
        return (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            "<contactinfo>\n"
            "    <contestname>Rag Chewing</contestname>\n"
            "</contactinfo>\n"
        ).encode("utf-8")
    if kind == "truncated":
        if args.format != "n1mm":
            sys.exit("malformed truncated applies to --format n1mm")
        return packet[: len(packet) // 2]
    if kind == "bad-length":
        if args.format == "n1mm":
            sys.exit("malformed bad-length applies to --format adif|envelope")
        if args.format == "envelope":
            payload = escape_xml("<call:99>HB9ABC <eor>")
            return (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                "<QsoLoggedInfoAdif>\n"
                f"    <ADIF>{payload}</ADIF>\n"
                "</QsoLoggedInfoAdif>\n"
            ).encode("utf-8")
        return "<call:99>HB9ABC <eor>".encode("utf-8")
    sys.exit(f"unknown malformed kind: {kind}")


def build_packet(args) -> bytes:
    # The normal packet is built first — the truncated malformed variant
    # cuts IT in half (an empty base would truncate to nothing).
    if args.format == "n1mm":
        packet = build_n1mm(args)
    elif args.format == "envelope":
        packet = build_envelope(args)
    else:
        packet = build_adif(args)
    if args.malformed:
        return build_malformed(args, packet)
    return packet


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Send crafted UDP datagrams to the PT7MS Bridge "
        "(docs/test-cases.md Phase 7). Synthetic calls only.")
    parser.add_argument("--format", choices=["n1mm", "envelope", "adif"],
                        default="n1mm", help="wire format (default: n1mm)")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=None,
                        help="default: 12060 for n1mm, 2333 otherwise")
    parser.add_argument("--call", default="TEST1",
                        help="contacted call (synthetic; '<script>' + --escape for TC1)")
    parser.add_argument("--station", default="PT7MS/M",
                        help="STATION_CALLSIGN — must match a stored API key")
    parser.add_argument("--band", default="20m", help="ADIF band (adif/envelope)")
    parser.add_argument("--freq", default="14.23000",
                        help="frequency in MHz; drives the n1mm band/txfreq tags")
    parser.add_argument("--mode", default="SSB")
    parser.add_argument("--qth", default="", help="optional QTH (TC4 edit variant)")
    parser.add_argument("--qso-date", default=None,
                        help="YYYYMMDD (default: today UTC)")
    parser.add_argument("--time-on", default=None,
                        help="HHMMSS (default: now UTC)")
    parser.add_argument("--escape", action="store_true",
                        help="HTML-escape the call inside the XML (TC1)")
    parser.add_argument("--malformed",
                        choices=["missing-fields", "bad-length", "truncated", "empty"],
                        default=None, help="send a deliberately broken packet (TC3)")
    parser.add_argument("--replace", action="store_true",
                        help="send the RUMlogNG edit wire (contactdelete + "
                             "contactreplace announcement + flat replacement) "
                             "— the plain contact must be known to the store; "
                             "pass --qth/--name edits for the replacement")
    parser.add_argument("--count", type=int, default=1,
                        help="how many times to send (TC4: 2)")
    parser.add_argument("--interval", type=float, default=0.5,
                        help="seconds between sends")
    parser.add_argument("--print", dest="print_only", action="store_true",
                        help="build and print the packet; do not send")
    args = parser.parse_args()

    if args.qso_date is None:
        args.qso_date = datetime.now(timezone.utc).strftime("%Y%m%d")
    if args.time_on is None:
        args.time_on = datetime.now(timezone.utc).strftime("%H%M%S")
    if args.port is None:
        args.port = N1MM_DEFAULT_PORT if args.format == "n1mm" else ADIF_DEFAULT_PORT
    if args.count < 1:
        sys.exit("--count must be >= 1")
    if not (len(args.qso_date) == 8 and args.qso_date.isdigit()):
        sys.exit("--qso-date must be YYYYMMDD")
    if not (len(args.time_on) == 6 and args.time_on.isdigit()):
        sys.exit("--time-on must be HHMMSS")
    try:
        float(args.freq)
    except ValueError:
        sys.exit("--freq must be a number in MHz (e.g. 14.23000)")

    packet = build_packet(args)

    if args.print_only:
        sys.stdout.buffer.write(packet)
        return

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        if args.replace:
            # The RUMlogNG edit wire: delete + announcement + flat
            # replacement, all inside the engine's 2 s delete-debounce so
            # the replacement cancels the delete.
            for label, datagram in [
                ("contactdelete", build_contactdelete(args)),
                ("contactreplace announcement", CONTACTREPLACE_ANNOUNCEMENT),
                ("flat replacement", build_flat_replacement(args)),
            ]:
                sock.sendto(datagram, (args.host, args.port))
                print(f"sent {len(datagram)} bytes to {args.host}:{args.port} "
                      f"({label})")
                time.sleep(0.2)
            return
        for i in range(args.count):
            sock.sendto(packet, (args.host, args.port))
            print(f"sent {len(packet)} bytes to {args.host}:{args.port} "
                  f"({args.format}{'/' + args.malformed if args.malformed else ''})"
                  f"{f' [{i + 1}/{args.count}]' if args.count > 1 else ''}")
            if i < args.count - 1:
                time.sleep(args.interval)


if __name__ == "__main__":
    main()