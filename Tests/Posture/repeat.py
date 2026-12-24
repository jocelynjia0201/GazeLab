"""Rerun exactly the same clip with missing frames and shorter calibration.
These variations are correlated. Never sum them as new independent observations.
"""
from report import read
import sys,csv,pathlib,subprocess,tempfile,json,statistics as st
root=pathlib.Path('.build/posture23')
frames=(root/'clip.jsonl').read_text().splitlines(True)
labels=json.loads((root/'targets.json').read_text())
def measure(name,rows,targets=labels):
    old=[r['map213'] for r in rows]
    new=[r['guarded'] for r in rows]
    def valid(r): return int(r['show'])
    def hit(r): return int(r['hit'])
    def y(r):return float(r['absoluteY'])
    def count(a,f):return sum(f(r) for r in a)
    def mean(a):return round(st.mean(y(r) for r in a if valid(r)),5) if any(map(valid,a)) else '-'
    def runs(a):
        changes=0
        for i,r in enumerate(a[1:],1):
            if r['target']==a[i-1]['target'] and r['action']!=a[i-1]['action'] and valid(r) and valid(a[i-1]):changes+=1
        return changes
    assert all((o['x'],o['show'])==(n['x'],n['show']) for o,n in zip(old,new))
    assert all(n['action']=='vertical' or o['y']==n['y'] for o,n in zip(old,new))
    def near(a):
        xs={float(t['start']):t['x'] for t in targets}
        return [valid(r) and ((float(r['x'])-xs[float(r['target'])])*1.6)**2+y(r)**2<.046**2 for r in a]
    def jumps(a):
        return sum(r['target']==s['target'] and valid(r) and valid(s) and
                   abs(float(r['y'])-float(s['y']))>.1 for r,s in zip(a,a[1:]))
    print(name,len(rows),count(old,valid),count(new,valid),count(old,hit),count(new,hit),
          sum(hit(o) and not hit(n) for o,n in zip(old,new)),sum(y(n)>y(o) for o,n in zip(old,new)),
          count(new,lambda n:n['action']=='vertical'),runs(new),mean(old),mean(new),sum(near(old)),sum(near(new)),jumps(old),jumps(new),sum(a and not b for a,b in zip(near(old),near(new))),sep=',')
print('trial,frames,oldShown,newShown,oldHits,newHits,lostHits,worse,adjusted,toggles,oldMean,newMean,oldNear,newNear,oldJumps,newJumps,lostNear')
rows=list(read(root/'clip.csv',['time']).values())
measure('original',rows)
for a in labels[9:]:
    measure('target'+str(a['start']),[r for r in rows if float(r['map213']['target'])==a['start']])
with tempfile.TemporaryDirectory() as tmp:
    src=pathlib.Path(tmp)/'input.jsonl'
    out=pathlib.Path(tmp)/'output.csv'
    def replay(name,values):
        src.write_text(''.join(values))
        with out.open('w') as file:
            subprocess.run([root/'replay','score',src,root/'targets.json'],check=True,stdout=file)
        measure(name,list(read(out,['time']).values()))
    for stride in (2,3):
        for off in range(stride):
            replay(f'stride{stride}.{off}',frames[off::stride])
    for offset in [0,3,6]:
        replay('gap'+str(offset),[f for i,f in enumerate(frames) if (i+offset)%17>2])
    stamps=[float(json.loads(f)['id'].split('@')[-1]) for f in frames]
    for delay in [0.5,1,1.5]:
        replay('cal'+str(delay),[f for t,f in zip(stamps,frames) if t>=labels[8]['end'] or any(
            a['start']+delay<=t<a['start']+delay+0.60 for a in labels[:9])])
    # Rotate one target out of the calibration set at a time. Score it as
    # an isolated segment after a gap. The new order is synthetic, never
    # treat these as extra recordings or as natural head/eye transitions.
    for index in range(9):
        order=[i for i in range(9) if i!=index]+[9+index%3,index]
        rotated=[]
        timed=[]
        for j,i in enumerate(order):
            a=labels[i]
            start=3*j
            rotated.append(dict(a,start=start,end=start+a['end']-a['start']))
            for t,frame in zip(stamps,frames):
                if a['start']<=t<a['end']:
                    f=json.loads(frame)
                    f['id']='frame@'+str(start+(t-a['start']))
                    timed.append(json.dumps(f)+'\n')
        src.write_text(''.join(timed))
        target=pathlib.Path(tmp)/'rotated.json'
        target.write_text(json.dumps(rotated))
        with out.open('w') as file:
            subprocess.run([root/'replay','score',src,target],check=True,stdout=file)
        result=list(read(out,['time']).values())
        if any('map213' not in r for r in result):
            print(f'rotate{index}',len(result),*(['noFit']*15),sep=',')
        else:measure('rotate'+str(index),result,rotated)
    # Further stress test. Vary the fixation window at *each* calibration
    # point, not just in lockstep. Keep all original test frames.
    import random
    rng=random.Random(214)
    for i in range(50):
        delays=[rng.uniform(.5,1.79) for a in labels[:9]]
        vals=[f for t,f in zip(stamps,frames) if t>=labels[8]['end'] or any(
            a['start']+dt<=t<a['start']+dt+.60 for dt,a in zip(delays,labels[:9]))]
        src.write_text(''.join(vals))
        with out.open('w') as file:
            subprocess.run([root/'replay','score',src,root/'targets.json'],check=True,stdout=file)
        result=list(read(out,['time']).values())
        if any('map213' not in r for r in result):
            print(f'vary{i}',len(result),*(['noFit']*15),sep=',')
        else:measure('vary'+str(i),result)
