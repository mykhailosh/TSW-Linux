import importlib.machinery
import importlib.util
import os
import pathlib
import signal
import unittest
from unittest.mock import patch


path = pathlib.Path(__file__).with_name('tsw-buttons')
loader = importlib.machinery.SourceFileLoader('tsw_buttons', str(path))
spec = importlib.util.spec_from_loader(loader.name, loader)
buttons = importlib.util.module_from_spec(spec)
loader.exec_module(buttons)


class FakeInput:
    def __init__(self, name, keys=(), absinfo=None, props=()):
        self.events = []

    def send(self, events):
        self.events.extend(events)

    def close(self):
        pass


class ButtonMappingTests(unittest.TestCase):
    def make_filter(self, config_path):
        with patch.object(buttons, 'CONF', config_path):
            conf = buttons.load_conf()
        with patch.object(buttons, 'UInput', FakeInput), patch.object(buttons, 'bits', return_value=[]):
            return buttons.Filter(conf, 0, {}, 0, None)

    def test_power_mapping_toggles_backlight(self):
        flt = self.make_filter(os.environ['BUTTON_CONFIG_POWER'])
        with patch.object(buttons, 'backlight_state', return_value=(123, 'on', False)), \
                patch.object(buttons, 'kill', return_value=True) as kill:
            flt.press(0)
            flt.release(0)
        kill.assert_called_once_with(123, signal.SIGUSR1)
        self.assertEqual(flt.kbd.events, [])

    def test_f12_mapping_emits_key_and_reports_activity(self):
        flt = self.make_filter(os.environ['BUTTON_CONFIG_F12'])
        with patch.object(buttons, 'backlight_state', return_value=(123, 'on', False)), \
                patch.object(buttons, 'kill', return_value=True) as kill:
            flt.press(0)
            flt.release(0)
        kill.assert_called_once_with(123, signal.SIGUSR2)
        self.assertEqual(flt.kbd.events, [(buttons.EV_KEY, 88, 1), (buttons.EV_KEY, 88, 0)])

    def test_f12_wakes_without_emitting_when_backlight_grabs(self):
        flt = self.make_filter(os.environ['BUTTON_CONFIG_F12'])
        with patch.object(buttons, 'backlight_state', return_value=(123, 'off', True)), \
                patch.object(buttons, 'kill', return_value=True) as kill:
            flt.press(0)
            flt.release(0)
        kill.assert_called_once_with(123, signal.SIGUSR2)
        self.assertEqual(flt.kbd.events, [])


if __name__ == '__main__':
    unittest.main()
