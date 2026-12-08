#!/usr/bin/env python3
"""Deterministic check of the installed-process comparison thresholds."""
import importlib.util
from pathlib import Path
import sys
sys.dont_write_bytecode=True
module=Path(__file__).resolve().parents[1]/'resource-profile.py'
spec=importlib.util.spec_from_file_location('metrics',module); metrics=importlib.util.module_from_spec(spec); spec.loader.exec_module(metrics)
def report(cpu,memory,windows=0):
    return {'scenario':'idle-closed','model':'test','macos':'fixture','seconds':60,'round_count':5,
            'component_names':[],'observed_states':[[['XTools'],windows,False]],
            'summary':{'cpu_pct':{'p50':cpu},'median_mib':{'p50':memory}}}
base=report(1,100)
assert not metrics.compare(report(1.49,119.9),base)['review_before_release']
assert metrics.compare(report(1.51,100),base)['review_before_release']
assert metrics.compare(report(1,120.1),base)['review_before_release']
try: metrics.compare(report(1,100,1),base)
except ValueError: pass
else: raise AssertionError('Mismatched window state accepted')
assert metrics.summarize([{'cpu_pct':i,'median_mib':i,'peak_mib':i} for i in [2,8,3,5,1]])['cpu_pct']=={'p50':3,'p95':8,'max':8}
print('Resource baseline: p50/p95, CPU and footprint limits, and state-isolation checks passed')
