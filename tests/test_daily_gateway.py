"""Exercise the automatic Mac transfer policy without a radio."""
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest

from pocket_libre import commands, gateway, watch, wifi


@pytest.mark.parametrize("battery,fail,expected", [
    (80,False,["Wi-Fi","Wi-Fi"]),
    (80,True,["Wi-Fi","Bluetooth"]),
    (10,False,["Bluetooth","Bluetooth"]),
])
async def test_gateway_transport(tmp_path,monkeypatch,battery,fail,expected):
    paths = []
    recs = [commands.Recording("2026-01-01", f"2026010100000{i}", 15) for i in range(2)]
    fake = AsyncMock()
    fake.__aenter__.return_value = fake
    fake.get_firmware.return_value = "1.8"
    fake.get_battery.return_value = battery
    fake.list_all_recordings.return_value = recs
    monkeypatch.setattr(commands,"PocketCommander",lambda *_:fake)
    monkeypatch.setattr("sys.platform","darwin")
    monkeypatch.setenv("POCKET_WIFI","auto")
    data = b"ID3"+bytes(110)

    async def download(_,rec,path):
        if fail and rec==recs[1]:
            raise wifi.WifiTransferError("dropped")
        paths.append("Wi-Fi")
        path.write_bytes(data)
        return SimpleNamespace(size=len(data))

    async def bluetooth(_,key,rec):
        if fail:
            assert rec==recs[1]
        paths.append("Bluetooth")
        return data,True

    monkeypatch.setattr(commands,"download_checked",bluetooth)
    monkeypatch.setattr(wifi.WifiSession,"start",AsyncMock())
    monkeypatch.setattr(wifi.WifiSession,"download",download)
    assert await watch.sync_new_recordings("device","key",tmp_path,gateway=True)==2
    assert paths==expected
    assert await watch.sync_new_recordings("device","key",tmp_path,gateway=True)==0
    client=AsyncMock()
    client.__aenter__.return_value=client
    client.post.return_value=SimpleNamespace(raise_for_status=lambda:None,json=lambda:{"id":"invalid"})
    monkeypatch.setattr(gateway.httpx,"AsyncClient",lambda **_:client)
    state=await gateway.drain(tmp_path,"https://local.invalid","test")
    assert state["pending"]==2 and state["battery"]==battery
    assert state["transport"]==expected[-1]
    client.post.return_value.json=lambda:{"id":gateway.hashlib.sha256(data).hexdigest()}
    state=await gateway.drain(tmp_path,"https://local.invalid","test")
    assert state["last_sync"] and state["pending"]==0
    await gateway.drain(tmp_path,"https://local.invalid","test")
    assert client.post.await_count==4
