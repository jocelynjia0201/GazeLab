"""Only the Brown public benchmark. No cookies, uploads or screen videos."""
import concurrent.futures, pathlib, subprocess, sys, struct, zlib, zipfile, re, json, os
os.umask(0o077)
root=pathlib.Path('.build/posture25')
root.mkdir(parents=True,exist_ok=True)
url='https://webgazer.cs.brown.edu/data/WebGazerETRA2018Dataset_Release20180420.zip'
def part(start,n):
    out=subprocess.check_output(['curl','-q','-fsS','--max-time','120','--retry','2','--range',f'{start}-{start+n-1}','--max-filesize',str(n),url])
    assert len(out)==n
    return out
idx=root/'index.bin'
if not idx.exists():idx.write_bytes(part(21262026159,1572864))
with (root/'toc.zip').open('wb') as f:
    f.seek(21262026159);f.write(idx.read_bytes())
z=zipfile.ZipFile(root/'toc.zip')
def fetch(task):
    i,folder,name=task
    path=root/folder/name
    if path.exists():return
    assert i.compress_size<55_000_000 and i.file_size<550_000_000
    raw=part(i.header_offset,i.compress_size+512)
    assert raw[:4]==b'PK\x03\x04'
    a,b=struct.unpack_from('<HH',raw,26)
    body=raw[30+a+b:30+a+b+i.compress_size]
    assert i.compress_type in [0,8]
    data=zlib.decompress(body,-15) if i.compress_type==8 else body
    assert len(data)==i.file_size and zlib.crc32(data)==i.CRC
    path.parent.mkdir(exist_ok=True)
    if name=='events.jsonl':
        # Discard all other activity, including typing, before any file write.
        rows=[]
        rawtext=data.decode('utf-8-sig')
        try:records=json.loads(rawtext)
        except ValueError:
            records=[json.loads(line.strip().rstrip(',')) for line in rawtext.splitlines() if line.strip().startswith('{') and 'dot_test' in line]
        if isinstance(records,dict):records=next(v for v in records.values() if isinstance(v,list))
        for r in records:
            if not re.search(r'/dot_test(_final)?(\.htm)?$',r.get('webpage','')):continue
            rows.append({k:v for k,v in r.items() if k in ('sessionId','epoch','event','time','screenX','screenY','type','windowInnerWidth','windowInnerHeight','windowOuterHeight','clientX','clientY')})
        assert rows, list(records[0].keys())
        data=b''.join(json.dumps(r).encode()+b'\n' for r in rows)
    path.write_bytes(data)
    print(folder,name,len(data),flush=True)
tasks=[]
for p in sys.argv[2:]:
    assert int(p) in (2,6,24)
    folder='P_%02d'%int(p)
    for i in z.filelist:
        if '/'+folder+'/' not in i.filename:continue
        f=i.filename.split('/')[-1]
        name=None
        if sys.argv[1]=='log':
            if f.endswith('.json'):name='events.jsonl'
            elif f=='final_dot_test_locations.tsv':name='targets.tsv'
        if sys.argv[1]=='video':
            if f.endswith('study-dot_test.webm'):name='first.webm'
            if f.endswith('study-dot_test_final.webm'):name='last.webm'
        if name:tasks.append((i,folder,name))
assert len(set((f,n) for _,f,n in tasks))==len(tasks)
with concurrent.futures.ThreadPoolExecutor(3) as pool:
    list(pool.map(fetch,tasks))
