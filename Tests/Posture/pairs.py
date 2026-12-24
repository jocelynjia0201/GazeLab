"""Use only targets absent from calibration. Never assign time to stills."""
import itertools,statistics as st,sys,math
from report import read
groups=read(sys.argv[1],['person','pose','target'])
def lookup(person,pose,target,key):
    return float(groups[str(person),str(pose),str(target)][key]['prediction'])
def trial(p,h,t):
    for method in ('map213','blend'):
        v=lookup(p,h,t,method)
        base=lookup(p,0,t,method)
        if not math.isfinite(base) or not math.isfinite(v):return False
    return True
print('group,method,attempts,paired,meanDrift,medianDrift,hit,meanAbsoluteError,ordered,orderPairs')
for label,people,poses in [('all',[1,2,8],[1,2,3,4,5,6,10,11,12]),('lower',[1,2,8],[4,6]),('P2',[2],[1,2,3,4,5,6,10,11,12])]:
    keys=list(itertools.product(people,poses,[t for t in range(21) if t%7 not in (0,3,6)]))
    keep={k for k in keys if trial(*k)}
    for method in ['map213','blend']:
        drift=[];errors=[];order=[]
        for p,h,t in sorted(keep):
            v=lookup(p,h,t,method)
            drift.append(abs(v-lookup(p,0,t,method)))
            errors.append(abs(v-t//7))
            if (p,h,t+7) in keep:order.append(v<lookup(p,h,t+7,method))
        print(label,method,len(keys),len(keep),round(st.mean(drift),4),round(st.median(drift),4),sum(e<.5 for e in errors),round(st.mean(errors),4),sum(order),len(order),sep=',')
