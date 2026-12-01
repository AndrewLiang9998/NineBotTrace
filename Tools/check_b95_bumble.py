#!/usr/bin/env python3
"""Two virtual Bumble controllers deliver split ANT status notifications to Trace's decoder."""
import asyncio
from pathlib import Path
from trace_ant_bms import StatusAssembler


async def probe():
    from bumble.controller import Controller
    from bumble.core import UUID
    from bumble.device import Device, Peer
    from bumble.gatt import Characteristic, Service
    from bumble.hci import Address
    from bumble.host import Host
    from bumble.link import LocalLink

    link = LocalLink()
    async def device(name, address):
        host = Host()
        host.controller = Controller(name, link=link)
        dev = Device(name, address=Address(address), host=host)
        await dev.power_on()
        return dev

    client = await device("trace-client", "F0:10:00:00:00:01")
    server = await device("trace-bms", "F0:10:00:00:00:02")
    service_id, status_id = UUID.from_16_bits(0xffe0), UUID.from_16_bits(0xffe1)
    status = Characteristic(status_id, Characteristic.Properties.NOTIFY, Characteristic.READABLE, b"")
    server.add_service(Service(service_id, [status]))
    await server.start_advertising()
    conn = await client.connect(server.random_address)
    try:
        peer = Peer(conn)
        services = await peer.discover_services([service_id])
        if len(services) != 1:
            raise AssertionError("virtual service missing")
        chars = await services[0].discover_characteristics([status_id])
        if len(chars) != 1:
            raise AssertionError("virtual characteristic missing")
        assembler, results = StatusAssembler(), asyncio.Queue()
        def received(data):
            for _, sample in assembler.feed(data):
                results.put_nowait(sample)
        await chars[0].subscribe(received)
        vector = bytes.fromhex((Path(__file__).parent / "fixtures/ant_bms_status.hex").read_text())
        for chunk_size in (7, 13, 20):
            for pos in range(0,len(vector),chunk_size):
                await server.notify_subscribers(status, vector[pos:pos+chunk_size])
            fields = await asyncio.wait_for(results.get(),2)
            if fields["voltageV"] != 50.88 or fields["socPercent"] != 10:
                raise AssertionError("virtual callback changed the reference telemetry")
    finally:
        await conn.disconnect()
    print("Bumble LocalLink: 3 split status frames decoded through virtual GATT")


if __name__ == "__main__":
    asyncio.run(asyncio.wait_for(probe(), 30))
