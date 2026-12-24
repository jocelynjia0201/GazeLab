"""Check whether horizontal averaging would spoil an existing two-axis hit."""
import csv,json,math,pathlib
from report import read
d=pathlib.Path('.build/posture23')
labels=json.loads((d/'targets.json').read_text())
by={str(a['start']):a for a in labels[9:]}
frames=read(d/'clip.csv',['time'])
print('group,horizontal,available,hits,spoiled,rescued,worseDistance')
for title in ['all']+list(by):
    for rule in ['original','keepX','averageX','fullBlend']:
        count=hits=lost=gained=worse=0
        for row in frames.values():
            o=row['map213']
            if title!='all' and o['target']!=title:continue
            a=by[o['target']]
            b=row['blend']
            c=row['guarded']
            def err(r):
                return math.hypot((float(r['x'])-a['x'])*1.6,float(r['y'])-a['y'])
            e0=err(o)
            if rule=='original':e=e0
            elif rule=='fullBlend':e=err(b)
            elif rule=='averageX' and c['action']=='vertical' and int(b['show']):
                e=err(dict(c,x=(float(b['x'])+float(o['x']))*.5))
            else:e=err(c)
            count+=math.isfinite(e)
            hits+=e<.046
            lost+=e0<.046 and not e<.046
            gained+=e<.046 and not e0<.046
            worse+=e>e0
        print(title,rule,count,hits,lost,gained,worse,sep=',')
