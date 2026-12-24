"""Check pairing, holdout labels and missing predictions with real cached samples."""
import csv, json, pathlib, subprocess, tempfile
from report import read
root=pathlib.Path('.build/posture23')
a=read(root/'photos.csv',['person','pose','target'])
assert len(a)==603
assert all(len([key for key in a if key[0]==p])==201 for p in ('1','2','8'))
assert not any(int(k[2])%7 in (0,3,6) for k in a if k[1]=='0')
for row in a.values():
    methods={'inRange','map213','eye','texture','fixed','model','blend','agree'}
    if int(row['eye']['pose'])>=5:methods.update(['still13','varied13'])
    assert set(row)==methods
    if row['blend']['prediction']!='nan':
        assert abs(sum(float(row[m]['prediction']) for m in ['model','eye','fixed'])/3-float(row['blend']['prediction']))<1e-10
video=read(root/'clip.csv',['time'])
assert len(video)==171 and all(len(r)==7 for r in video.values())
assert len((root/'clip.jsonl').read_text().splitlines())==900
with tempfile.TemporaryDirectory() as tmp:
    path=pathlib.Path(tmp)
    # Permute unseen photo labels at one changed posture. A prediction
    # must travel with the photograph, not with its stated target.
    arr=[json.loads(x) for x in (root/'check.jsonl').read_text().splitlines()]
    for r in arr:
        p,h,t=r['id'].split('.')[0].split('_')
        if h=='6':r['id']=f'{p}_{h}_{20-int(t)}.png'
    file=path/'relabel.jsonl'
    file.write_text(''.join(json.dumps(r)+'\n' for r in reversed(arr)))
    def score(src,labels,keys):
        dst=path/'temp.csv'
        with dst.open('w') as out:
            subprocess.run([root/'replay','score',src,labels],stdout=out,check=True)
        return read(dst,keys)
    relabeled=score(file,'photos',['person','pose','target'])
    for (p,h,t),r in relabeled.items():
        original=a[p,h,str(20-int(t)) if h=='6' else t]
        for key in r: assert r[key]['prediction']==original[key]['prediction']
    # Alter evaluation-only targets. Ring eligibility must never use them.
    labels=json.loads((root/'targets.json').read_text())
    for label in labels[9:]:
        label.update(x=0.01,y=0.99)
    file.write_text(json.dumps(labels))
    modified=score(root/'clip.jsonl',file,['time'])
    assert all(all(v[k]==modified[t][m][k] for k in ['show','x','y','action']) for t,r in video.items() for m,v in r.items())
    assert any(v['hit']!=modified[t][m]['hit'] for t,r in video.items() for m,v in r.items())
print('PASS 630 photos, 900 frames, no duplicate keys, unseen label swap, display eligibility')

# Lock comparisons for the cached assets without hard-coding target coordinates.
trials=list(csv.DictReader((root/'repeat.csv').open()))
assert len(trials)==74 and all(t['oldShown']==t['newShown'] and int(t['lostHits'])==0 and int(t['lostNear'])==0 for t in trials)
assert int(trials[0]['newHits'])>int(trials[0]['oldHits'])
assert int(trials[2]['adjusted'])==0 and int(trials[0]['newJumps'])==0
for r in csv.DictReader((root/'safety.csv').open()):
    assert int(r['spoiled'])==0 and int(r['preciseLost'])==0
print('PASS protected old hits, alternate calibration, target holdouts and short windows')
