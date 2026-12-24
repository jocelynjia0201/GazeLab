"""Sensitivity test. Use distance to top of image only in the range check.
The image content and all eye model predictions remain identical.
"""
import json,pathlib,struct
root=pathlib.Path('.build/posture23')
with (root/'aligned.jsonl').open('w') as out:
    for line in (root/'photos.jsonl').read_text().splitlines():
        f=json.loads(line)
        name=f['id']
        assert pathlib.Path(name).name==name
        with (root/('photos'+name.split('_')[0])/name).open('rb') as file:
            w,h=struct.unpack('>II',file.read(24)[16:24])
        if f.get('pose'):f['pose'][1]-=h
        print(json.dumps(f),file=out)
