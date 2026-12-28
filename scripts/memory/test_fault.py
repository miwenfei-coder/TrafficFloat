import json,subprocess,tempfile,unittest
from pathlib import Path
from unittest.mock import patch,Mock
import memory_watch as w,flow_export as f

class Fault(unittest.TestCase):
 def setUp(self):
  t=tempfile.TemporaryDirectory();self.addCleanup(t.cleanup)
  self.r=Path(t.name);self.s={};self.now=10000
  for m in [patch.object(w,'ROOT',self.r),patch.object(w.time,'sleep')]:
   m.start();self.addCleanup(m.stop)
 def step(self,l=1,p=True,dt=30,swap=True):
  self.now+=dt
  self.s,msg=w.evaluate(self.s,self.now,l,48,{'1@now':(1,'App')} if p else None,swap)
  return msg
 def test_transient(self):
  with patch.object(w,'command',side_effect=['1',str(48*w.G)]),patch.object(w,'processes',side_effect=[subprocess.TimeoutExpired('secret123',4),{'2@ok':(3,'App')}]) as m:
   self.assertTrue(w.sample()[2]);self.assertEqual(m.call_count,2)
   text=(self.r/'diagnostics.jsonl').read_text()
   self.assertNotIn('secret123',text);self.assertIn('retry-ok',text)
 def test_bound(self):
  with patch.object(w,'processes',side_effect=OSError('secret')) as m,patch.object(w,'command',side_effect=['4',str(48*w.G)]):
   self.assertEqual(w.sample(),(4,48,None));self.assertEqual(m.call_count,2)
 def test_stage(self):
  with patch.object(w,'command',side_effect=['1',str(w.G),'1 Mon Dec 28 14:00:00 2026 App',subprocess.TimeoutExpired('secret',4),'1 Mon Dec 28 14:00:00 2026 App',OSError()]):
   self.assertIsNone(w.sample()[2])
  self.assertEqual([json.loads(x)['stage'] for x in (self.r/'diagnostics.jsonl').read_text().splitlines()],['top','top'])
 def test_log(self):
  for _ in range(160):w.diagnostic('secret',w.time.monotonic(),'sensitive',1)
  p=self.r/'diagnostics.jsonl'
  self.assertEqual(len(p.read_text().splitlines()),128);self.assertEqual(p.stat().st_mode&0o777,0o600)
  self.assertNotIn('secret',p.read_text());self.assertNotIn('sensitive',p.read_text())
 def test_fault(self):
  self.assertFalse(self.step(p=False));self.assertFalse(self.step(p=False))
  self.assertIn('采样不完整',self.step(p=False)[0]);self.assertFalse(self.step(p=False))
  self.assertFalse(self.step());self.assertFalse(self.step(p=False));self.assertFalse(self.step())
  self.assertFalse(self.step(dt=90));self.assertEqual(self.step(),['监控采样已恢复']);self.assertFalse(self.step())
 def test_pressure(self):
  self.assertIn('严重',self.step(4,False)[0]);self.assertFalse(self.step(4,False))
  self.assertIn('采样不完整',self.step(4,False)[0]);self.assertFalse(self.step(None,False))
  self.assertFalse(self.step());self.assertCountEqual(self.step(),['监控采样已恢复','内存压力已恢复']);self.assertFalse(self.step())
 def test_missing_swap(self):
  for _ in range(3):msg=self.step(swap=False)
  self.assertTrue(msg);self.assertEqual(self.s['monitor'],'fault')
 def test_lock_busy(self):
  n=Mock()
  with patch.object(f,'claim',side_effect=BlockingIOError()),patch.object(f,'swap',return_value=0):
   f.deliver(self.r,100,(4,48,None),['warning'],n);n.assert_not_called()
 def test_gap(self):
  self.step(p=False);self.step(p=False);self.assertFalse(self.step(p=False,dt=70))
 def test_mixed(self):
  self.step(p=False);self.step(p=False);self.assertEqual(len(self.step(4,False)),2)
 def test_zero(self):
  with patch.object(f,'swap',return_value=0),patch.object(w,'sample',return_value=(1,48,{'2@x':(1,'App')})),patch.object(w,'notify') as n:
   self.assertEqual(w.agent(),0);n.assert_not_called()
  self.assertEqual(json.loads((self.r/'flow.json').read_text())['monitor'],'ok')
