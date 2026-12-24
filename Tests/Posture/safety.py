"""Report static proposals, never impute a ring or a time series to a still."""
import csv,math,statistics as st,pathlib
from report import read
d=pathlib.Path('.build/posture23')
photos=read(d/'photos.csv',['person','pose','target'])
print('source,group,total,inRange,oldHits,proposedHits,adjusted,rescued,spoiled,worse,preciseLost,missingProposals,recoveryTest,recoveryWrong,pairs,oldDrift,newDrift')
def stats(source,name,rows):
    ok=old=new=changed=gain=loss=worse=narrow=missing=restore=wrong=0
    start=[];end=[]
    for r in rows:
        t=int(r['k'])
        target=0.1+0.4*(t//7)
        a,b=r['oy'],r['newY']
        if r['recover']:
            restore+=1
            wrong+=not abs(r['by']-target)<.20
        if not r['range']:
            assert not r['adjust']
            continue
        ok+=1
        if not math.isfinite(a):
            missing+=1
            assert not r['adjust'] and not math.isfinite(b)
            continue
        assert math.isfinite(b)
        before,after=abs(a-target),abs(b-target)
        old+=before<.2
        new+=after<.2
        changed+=a!=b
        gain+=after<.2<=before
        loss+=before<.2<=after
        worse+=after>before
        narrow+=before<.015<=after
        if r['base']==0 and t%7 not in (0,3,6):
            base=float(photos[str(int(r['person'])),'0',str(t)]['map213']['prediction'])
            if math.isfinite(base):
                start.append(abs((a-.1)/.4-base))
                end.append(abs((b-.1)/.4-base))
    def avg(a):return round(st.mean(a),4) if a else '-'
    assert new==old+gain-loss
    print(source,name,len(rows),ok,old,new,changed,gain,loss,worse,narrow,missing,restore,wrong,len(start),avg(start),avg(end),sep=',')
for src in ['routes','aligned']:
    rows=[{k:float(v) for k,v in row.items()} for row in csv.DictReader((d/(src+'.csv')).open())]
    assert len(rows)==3*10*9*21
    a=[r for r in rows if not r['base']]
    stats(src,'usual',a)
    stats(src,'lower',[r for r in a if r['pose'] in (4,6)])
    stats(src,'tilt',[r for r in a if abs(r['pitch'])>=4.99])
    stats(src,'otherCalibration',[r for r in rows if r['base']])
    for p in [1,2,8]:stats(src,'p'+str(p),[r for r in a if r['person']==p])
