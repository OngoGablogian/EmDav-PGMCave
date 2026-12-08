import fs from 'node:fs';
import path from 'node:path';
import { inflateRawSync, crc32 } from 'node:zlib';
import { createHash, randomUUID } from 'node:crypto';

const [index, archives, target] = process.argv.slice(2);
const manifests = JSON.parse(fs.readFileSync(index, 'utf8'));
const sha256 = b => createHash('sha256').update(b).digest('hex');
const crcHex = n => n.toString(16).padStart(8, '0');
const zipEntries = [];
function readAt(fd, length, pos) {
    const b = Buffer.alloc(length);
    if (fs.readSync(fd, b, 0, length, pos) !== length) throw Error('Truncated ZIP');
    return b;
}
for (const zip of fs.readdirSync(archives).filter(x=>/\.zip$/i.test(x))) {
    const file = path.join(archives, zip);
    const fd = fs.openSync(file,'r');
    try {
        const size = fs.fstatSync(fd).size;
        const tail = readAt(fd, Math.min(size,65557), Math.max(0,size-65557));
        const p = tail.lastIndexOf(Buffer.from('504b0506','hex'));
        if (p < 0 || p+22+tail.readUInt16LE(p+20)!==tail.length) throw Error('Invalid ZIP directory '+zip);
        const entries = tail.readUInt16LE(p+10);
        const central = readAt(fd,tail.readUInt32LE(p+12),tail.readUInt32LE(p+16));
        let i = 0;
        for (let n=0;n<entries;n++) {
            if (central.readUInt32LE(i)!==0x02014b50) throw Error('Invalid ZIP record '+zip);
            const nameLen=central.readUInt16LE(i+28), name=central.toString('utf8',i+46,i+46+nameLen);
            if (!name.endsWith('/')) zipEntries.push({file,zip:zip.toLowerCase(),name:path.posix.basename(name).toLowerCase(),
              crc:crcHex(central.readUInt32LE(i+16)),method:central.readUInt16LE(i+10),packed:central.readUInt32LE(i+20),
              length:central.readUInt32LE(i+24),offset:central.readUInt32LE(i+42)});
            i+=46+nameLen+central.readUInt16LE(i+30)+central.readUInt16LE(i+32);
        }
    } finally { fs.closeSync(fd); }
}
const checksums = new Map();
const leaves = m=>m.parts.flatMap(p=>p.parts||[p]).filter(p=>p.name);
for (const m of manifests) for (const p of leaves(m)) {
    if(p.crc) {
        const name=p.name.toLowerCase();
        if(!checksums.has(name)) checksums.set(name,new Set());
        checksums.get(name).add(p.crc.toLowerCase());
    }
}
function resolveChip(p,m) {
    const name=p.name.toLowerCase(), references=checksums.get(name);
    const expected=p.crc?.toLowerCase() || (references?.size===1 ? [...references][0]:null);
    const scopes=m.archives.map(n=>n.toLowerCase());
    let candidates=zipEntries.filter(e=>expected ? e.crc===expected : scopes.includes(e.zip)&&e.name===name);
    if(!expected && new Set(candidates.map(e=>e.crc)).size>1) throw Error('Ambiguous reference '+p.name);
    candidates.sort((a,b)=>Number(scopes.includes(b.zip))-Number(scopes.includes(a.zip)) || Number(b.name===name)-Number(a.name===name));
    if(!candidates.length) throw Error(p.name+(expected?' ['+expected+']':' [no reference CRC]'));
    return candidates[0];
}
function readChip(e) {
    const fd=fs.openSync(e.file,'r');
    let data;
    try {
        const l=readAt(fd,30,e.offset);
        if(l.readUInt32LE(0)!==0x04034b50) throw Error('Invalid local header '+e.name);
        const raw=readAt(fd,e.packed,e.offset+30+l.readUInt16LE(26)+l.readUInt16LE(28));
        if(e.method===8) data=inflateRawSync(raw);
        else if(e.method===0) data=raw;
        else throw Error('Unsupported ZIP method '+e.method);
    } finally {fs.closeSync(fd);}
    if(data.length!==e.length || crcHex(crc32(data))!==e.crc) throw Error('Damaged chip '+e.name);
    return data;
}
function bytes(p, selected) {
    if(p.kind==='interleave'){
        if(p.output!=='16' || p.parts.length!==2 || [...p.parts.map(x=>x.map)].sort().join()!=='01,10') throw Error('Unsupported lane map');
        const [a,b]=['01','10'].map(lane=>bytes(p.parts.find(x=>x.map===lane),selected));
        if(a.length!==b.length) throw Error('Unequal byte lanes');
        const out=Buffer.allocUnsafe(a.length*2);
        for(let i=0;i<a.length;i++){out[2*i]=a[i];out[2*i+1]=b[i];}
        return out;
    }
    if(p.kind!=='part') throw Error('Unexpected element '+p.kind);
    if(p.name){
        const whole=readChip(selected.get(p)), start=Number(p.offset||0), end=p.length ? start+Number(p.length):whole.length;
        if(!Number.isSafeInteger(start)||!Number.isSafeInteger(end)||start<0||end<start||end>whole.length) throw Error('Invalid slice '+p.name);
        return whole.subarray(start,end);
    }
    const hex=p.text.replace(/\s/g,'');
    if(!/^(?:[\da-f]{2})+$/i.test(hex)) throw Error('Invalid inline data');
    const data=Buffer.from(hex,'hex'), repeat=Number(p.repeat||1);
    if(!Number.isSafeInteger(repeat)||repeat<1) throw Error('Invalid repeat');
    if(repeat===1) return data;
    return Buffer.alloc(data.length*repeat,data);
}
const ordered=manifests.toSorted((a,b)=>(a.set==='theglad'?0:a.set==='dmnfrnt'?1:2)-(b.set==='theglad'?0:b.set==='dmnfrnt'?1:2));
const rows=[], used=new Set();
let invalid=0;
for (const m of ordered) {
    const row={set:m.set,title:m.title,manifest:m.manifest}, selected=new Map(), missing=[];
    for(const p of leaves(m)) {try{selected.set(p,resolveChip(p,m));}catch(e){missing.push(e.message);}}
    if(missing.length){rows.push({...row,status:'missing',missing}); continue;}
    let temp;
    try {
        const assembled=Buffer.concat(m.parts.map(p=>bytes(p,selected)));
        const regions=[];
        let i=2;
        while(i<assembled.length) {
            if(i+9>assembled.length) throw Error('Truncated region header at '+i);
            const id=assembled[i], size=assembled.readUInt32BE(i+1),base=assembled.readUInt32BE(i+5);
            if(id>10||!size||i+9+size>assembled.length) throw Error('Invalid region at '+i+' ID '+id+' size '+size);
            regions.push({id,size,base});i+=9+size;
        }
        const digest=sha256(assembled);
        if(m.set==='dmnfrnt'&&digest!=='3a591b6818532713b10ce90b147e84c68db20d6e367400610c1287cf8b55af89') throw Error('Mismatch against independently verified Demon Front');
        let stem=m.set;
        if(stem==='puzzli2' && /, TW\)/i.test(m.title)) stem+='-tw';
        if(!/^[a-z0-9_-]+$/.test(stem)||used.has(stem)) throw Error('Duplicate or invalid output stem '+stem);
        used.add(stem);
        const file=path.join(target,stem+'.rom');
        if(fs.existsSync(file)) {
            if(sha256(fs.readFileSync(file))!==digest) throw Error('Conflicting pre-existing image '+file);
        } else {
            temp=file+'.'+randomUUID()+'.tmp';
            fs.writeFileSync(temp,assembled,{flag:'wx'});
            if(sha256(fs.readFileSync(temp))!==digest) throw Error('Readback failure '+file);
            fs.renameSync(temp,file);temp=null;
        }
        rows.push({...row,status:'packed',filename:path.basename(file),bytes:assembled.length,sha256:digest,board:assembled[0],variant:assembled[1],regions});
        console.log('PACKED',stem,assembled.length,digest);
    } catch(e) {invalid++; rows.push({...row,status:'invalid',reason:e.message});console.error('INVALID',m.title,e.message);}
    finally {if(temp&&fs.existsSync(temp)) fs.unlinkSync(temp);}
}
fs.writeFileSync(path.join(target,'pack-results.json'),JSON.stringify(rows,null,2)+'\n');
console.log('Totals',Object.groupBy(rows,r=>r.status) && Object.fromEntries(Object.entries(Object.groupBy(rows,r=>r.status)).map(([k,v])=>[k,v.length])));
if(invalid) process.exitCode=1;
