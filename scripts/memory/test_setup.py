import sys, unittest, tempfile, plistlib
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parent))
import setup_flow as setup

class Installation(unittest.TestCase):
    def test_local_peer_and_uninstall(self):
        with tempfile.TemporaryDirectory() as tmp:
            home=Path(tmp)
            (home/'.Trash').mkdir()
            with patch.object(Path,'home',return_value=home), patch.object(setup,'ROOT',home/'state'), patch.object(setup,'PLIST',home/'Agents/test.plist'), patch.object(setup,'launch',return_value=1) as launch:
                def run(*args):
                    with patch.object(sys,'argv',['setup_flow.py',*args]):setup.main()
                run('install')
                self.assertEqual((setup.ROOT/'peer').read_text(),'')
                self.assertEqual(plistlib.loads(setup.PLIST.read_bytes())['StartInterval'],30)
                with self.assertRaises(SystemExit):run('install')
                for alias in ['a;b','-o','user@host','a b','a\n']:
                    with self.assertRaises(SystemExit):setup.set_peer(alias)
                run('peer','office-mac')
                self.assertEqual((setup.ROOT/'peer').read_text(),'office-mac')
                run('local')
                self.assertEqual((setup.ROOT/'peer').read_text(),'')
                launch.return_value=0
                run('uninstall')
                self.assertFalse(setup.PLIST.exists())
                self.assertFalse(setup.ROOT.exists())
