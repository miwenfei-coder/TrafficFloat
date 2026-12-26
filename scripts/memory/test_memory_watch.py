import sys,unittest,json,tempfile
from pathlib import Path
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parent))
import memory_watch as w

class Cases(unittest.TestCase):
 def setUp(self):
  self.s={};self.t=10000
 def tick(self,m=1,level=1,key='1234@first',dt=30):
  self.t+=dt
  self.s,msg=w.evaluate(self.s,self.t,level,48,None if m is None else {key:(m,'Python')})
  return msg
 def test_incident(self):
  self.assertIn('1234',self.tick(143)[0]);self.assertFalse(self.tick(147))
 def test_warning(self):
  self.assertFalse(self.tick(level=2));self.assertTrue(self.tick(level=2));self.assertFalse(self.tick(level=2));self.assertTrue(self.tick(level=4));self.tick();self.assertTrue(self.tick(level=4))
 def test_steady_model(self):
  for i in range(120):self.assertFalse(self.tick(18+i%2))
 def test_sustained(self):
  self.assertFalse(self.tick(24));self.assertTrue(self.tick(24));self.assertFalse(self.tick(25));self.assertTrue(self.tick(49))
 def test_growth(self):
  self.tick(6);self.tick(7);self.assertTrue(self.tick(8));self.assertFalse(self.tick(10));self.tick(5);self.tick(6);self.assertTrue(self.tick(8))
 def test_reuse(self):
  self.tick(5);self.tick(7);self.assertFalse(self.tick(14,key='1234@other'))
 def test_gap(self):
  self.tick(25,2);self.assertFalse(self.tick(32,2,dt=800));self.assertTrue(self.tick(80,dt=1000))
 def test_failure(self):
  self.tick(25,2);self.assertFalse(self.tick(None,None));self.assertFalse(self.tick(25,2))
  self.tick(None,None);self.tick(None,None);self.assertTrue(self.tick(None,None));self.assertFalse(self.tick(None,None))
 def test_cooldown(self):
  self.tick(55)
  for i in range(59):self.assertFalse(self.tick(55))
  self.assertTrue(self.tick(55))
 def test_units(self):
  self.assertEqual(w.gib('143G+'),143);self.assertEqual(w.gib('8192M-'),8)
 def test_private_state(self):
  with tempfile.TemporaryDirectory() as td,patch.object(w,'ROOT',Path(td)),patch.object(w,'sample',return_value=(1,48,{'1@now':(143,'Python')})),patch.object(w,'notify') as mock:
   self.assertEqual(w.agent(),0);mock.assert_called_once()
   p=Path(td)/'state.json';self.assertNotIn('Python',p.read_text());self.assertEqual(p.stat().st_mode&0o777,0o600)
   (Path(td)/'paused').touch();w.agent();mock.assert_called_once()
 def test_reuse_inside_sample(self):
  with patch.object(w,'identities',side_effect=[{'1':('old','a'),'2':('ok','b')},{'1':('new','a'),'2':('ok','b')}]),patch.object(w,'command',return_value='1 143G\n2 9G'):
   self.assertEqual(list(w.processes()),['2@ok'])
if __name__=='__main__':unittest.main()
