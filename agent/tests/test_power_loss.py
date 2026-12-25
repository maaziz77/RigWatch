"""A power cut can turn a file that was being saved into zero bytes. The agent must still start."""

import logging

from rigwatch_agent import __main__ as cli
from rigwatch_agent.config import Settings, load_or_create_token
from rigwatch_agent.devices import DeviceRegistry


def zero(path):
    path.write_bytes(b"\0" * path.stat().st_size)


def test_damaged_devices_come_back_from_the_backup(tmp_path):
    device, token = DeviceRegistry(tmp_path).add("iPad")
    zero(tmp_path / "devices.json")
    registry = DeviceRegistry(tmp_path)
    assert registry.find(token).id == device.id
    assert (tmp_path / "devices.json.damaged").exists()
    assert DeviceRegistry(tmp_path).find(token)  # and the main file is whole again


def test_backup_never_brings_back_an_unpaired_device(tmp_path):
    registry = DeviceRegistry(tmp_path)
    device, token = registry.add("iPad")
    registry.revoke(device.id)
    zero(tmp_path / "devices.json")
    assert DeviceRegistry(tmp_path).find(token) is None


def test_backup_is_made_for_lists_from_older_versions(tmp_path):
    _, token = DeviceRegistry(tmp_path).add("iPad")
    (tmp_path / "devices.backup.json").unlink()
    DeviceRegistry(tmp_path)
    zero(tmp_path / "devices.json")
    assert DeviceRegistry(tmp_path).find(token)


def test_both_copies_damaged_starts_with_no_devices(tmp_path):
    DeviceRegistry(tmp_path).add("iPad")
    zero(tmp_path / "devices.json")
    zero(tmp_path / "devices.backup.json")
    assert DeviceRegistry(tmp_path).list() == []


def test_damaged_config_and_token(tmp_path):
    token = load_or_create_token(tmp_path)
    assert load_or_create_token(tmp_path) == token
    zero(tmp_path / "token")
    new = load_or_create_token(tmp_path)
    assert new != token and "\0" not in new and len(new) > 30
    (tmp_path / "config.json").write_bytes(b"\0" * 52)
    assert Settings.load(tmp_path).port == 8766


def test_a_crash_at_start_is_logged(tmp_path, monkeypatch, caplog):
    def boom(*_):
        raise RuntimeError("broken")

    monkeypatch.setattr(cli, "load_or_create_token", boom)
    with caplog.at_level(logging.ERROR):
        assert cli.main(["--data-dir", str(tmp_path)]) == 1
    assert "Agent stopped" in caplog.text and "broken" in caplog.text
