"""Listen for Mi Body Composition Scale 2 (XMTZC05HM, BLE name "MIBFS") broadcasts.

The scale broadcasts each measurement in BLE advertisement service data
(UUID 0x181B, Body Composition) — no pairing or Zepp needed.

Usage: python miscale_listen.py [seconds]
"""
import asyncio, sys, json, datetime as dt
from bleak import BleakScanner

BODY_COMP = "0000181b-0000-1000-8000-00805f9b34fb"
seen = {}


def decode(d: bytes):
    if len(d) != 13:
        return None
    c0, c1 = d[0], d[1]
    lbs = bool(c0 & 0x01)
    catty = bool(c1 & 0x40)
    stabilized = bool(c1 & 0x20)
    removed = bool(c1 & 0x80)
    has_imp = bool(c1 & 0x02)
    year = int.from_bytes(d[2:4], "little")
    ts = f"{year:04d}-{d[4]:02d}-{d[5]:02d} {d[6]:02d}:{d[7]:02d}:{d[8]:02d}"
    imp = int.from_bytes(d[9:11], "little")
    raw_w = int.from_bytes(d[11:13], "little")
    if lbs:
        w, unit = raw_w / 100, "lb"
    elif catty:
        w, unit = raw_w / 100, "jin"
    else:
        w, unit = raw_w / 200, "kg"
    return dict(time=ts, weight=w, unit=unit, impedance=imp if has_imp else None,
                stabilized=stabilized, removed=removed, raw=d.hex())


def cb(dev, adv):
    sd = adv.service_data.get(BODY_COMP)
    name = adv.local_name or dev.name
    if sd is None and name != "MIBFS":
        return
    if dev.address not in seen:
        seen[dev.address] = True
        print(f"# found {name} {dev.address} rssi={adv.rssi}", flush=True)
    if sd:
        if seen.get("last") == bytes(sd):
            return  # the scale repeats each packet many times
        seen["last"] = bytes(sd)
        r = decode(bytes(sd))
        print(json.dumps(r) if r else f"# raw {bytes(sd).hex()}", flush=True)


async def main(secs):
    async with BleakScanner(cb):
        await asyncio.sleep(secs)
    if not seen:
        print("# no scale seen")


if __name__ == "__main__":
    asyncio.run(main(float(sys.argv[1]) if len(sys.argv) > 1 else 60))
