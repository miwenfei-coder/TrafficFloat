import json,sys,unittest,tempfile
from pathlib import Path
from unittest.mock import patch,Mock
sys.path.insert(0,str(Path(__file__).resolve().parent))
import flow_export as f
class Export(unittest.TestCase):
 def test_private(self):
  with tempfile.TemporaryDirectory() as d,patch.object(f,'swap',return_value=2.75):
   root=Path(d)
   f.export(root,100,(1,48,{str(i)+'@time':(i,'App') for i in range(1,6)}),[])
   p=root/'flow.json';r=json.loads(p.read_text())
   self.assertEqual([v['pid'] for v in r['top']],[5,4,3]);self.assertEqual(p.stat().st_mode&0o777,0o600)
   self.assertEqual(r['swapGiB'],2.75)
 def test_fallback(self):
  with tempfile.TemporaryDirectory() as d,patch.object(f,'swap',return_value=None),patch.object(f.time,'sleep'):
   root=Path(d);n=Mock();r=(None,None,None)
   self.assertTrue(f.claim(root,100));f.deliver(root,100,r,['test'],n);n.assert_not_called()
   f.deliver(root,130,r,['test'],n);n.assert_called_once()
   self.assertFalse(f.claim(root,130))
   with patch.object(f,'export',side_effect=OSError()):f.deliver(root,160,r,['test'],n)
   self.assertEqual(n.call_count,2)
 def test_swap(self):
  with patch.object(f.subprocess,'check_output',return_value='total = 20480.00M  used = 1536.00M  free = 0M'):
   self.assertEqual(f.swap(),1.5)
