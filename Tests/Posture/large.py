"""Static research only. Compare unseen posture with a known second posture.
Only use labels of calibration keys when fitting. Subjects are never pooled
except in the explicitly named leave-one-person-out comparator.
"""
import csv,math,statistics as st,pathlib
root=pathlib.Path('.build/posture23')
rows=[{k:float(v) for k,v in r.items()} for r in csv.DictReader((root/'aligned.csv').open())]
data={(r['person'],r['pose'],r['k']):r for r in rows if not r['base']}
people=[1,2,8]
poses=[1,2,3,4,5,6,10,11,12]
def y(r):return .1+.4*(r['k']//7)
def x(r):return .1+.8*(r['k']%7)/6
def angle(r):return r['pitch']*math.pi/18
def slope(train):
    z=[r for r in train if math.isfinite(r['by'])]
    return sum(angle(r)*(y(r)-r['by']) for r in z)/(.15*len(z)+sum(angle(r)**2 for r in z))
print('protocol,group,method,total,available,row,cell,rescued,lost,worse,mae')
def report(name,values):
    for group,samples in [('all',values),('tilt',[v for v in values if abs(v[0]['pitch'])>=4.99]),
                           ('lower',[v for v in values if v[0]['pose'] in (4,6)])]:
        if not samples:continue
        for method in samples[0][1]:
            hit=cell=rescued=lost=worse=0
            errors=[]
            for r,methods in samples:
                a,b=methods[method]
                if not math.isfinite(b):continue
                e=abs(b-y(r));old=abs(r['oy']-y(r))
                errors.append(e)
                hit+=e<.2
                cell+=e<.2 and abs(a-x(r))<.8/12
                rescued+=e<.2<=old
                lost+=old<.2<=e
                worse+=e>old
            print(name,group,method,len(samples),len(errors),hit,cell,rescued,lost,worse,round(st.mean(errors),5),sep=',')
def methods(r):
    return {'raw213':(r['ox'],r['oy']),'blend':(r['bx'],r['by'])}
all_rows=[]
for p in people:
    w=slope([r for r in rows if r['person']!=p])
    for (i,h,k),r in data.items():
        if i==p:all_rows.append((r,{**methods(r),'others':(r['bx'],r['by']+w*angle(r))}))
report('allBeforeGate',all_rows)
report('outside',[(r,a) for r,a in all_rows if not r['range']])
keys=[2,18,4,16]
def trial(source,same=False):
    out=[]
    for p in people:
        train=[data[p,h,k] for h,k in zip(source,keys)]
        w=slope(train)
        residual=st.mean(y(t)-t['by'] for t in train)
        for (i,h,k),r in data.items():
            if i!=p or k in keys or (h in source)!=same or r['range']:continue
            # Only extra calibration labels can influence the prediction.
            change=max(-.18,min(.18,angle(r)*w))
            results={**methods(r),'ownPitch':(r['bx'],r['by']+change),
                     'ownOffset':(r['bx'],r['by']+residual)}
            # Conservative comparator. Never display these extrapolations.
            # Require agreement about the direction and keep half the gap.
            for margin in (.20,.25,.30):
                proposals=[r['by'],r['by']+change,r['by']+residual]
                point=r['oy']
                if (math.isfinite(point) and all(0<=z<=1 for z in proposals)
                    and abs(r['fy']-r['my'])<=.10 and abs(change-residual)<=.10):
                    if max(proposals)<point-margin:point=max(point-.25,(max(proposals)+point)*.5)
                    elif min(proposals)>point+margin:point=min(point+.25,(min(proposals)+point)*.5)
                results['half'+str(int(100*margin))]=(r['ox'],point)
            out.append((r,results))
    return out
report('varied1234',trial([1,2,3,4]))
report('seenSecond',sum([trial([h]*4,True) for h in poses],[]))
for h in poses:report('unseenAfter'+str(h),trial([h]*4))
