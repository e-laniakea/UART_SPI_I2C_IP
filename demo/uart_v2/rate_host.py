"""Independent peer and readout for uart_rate_probe.sv. Time unit at the pin is 20 ns."""
import csv
import time
PAT=[0x55,0xaa,0,0xff,0x7f,0x80,0xc3,0x3c]
COUNTERS=('rx_count','rx_misaligned','frame_err','parity_err','tx_bad_data','tx_bad_framing','tx_bad_parity')
def config(fmt,div,frac=0,strict=True):
    return int(strict)<<31 | frac<<23 | div | (int(fmt[0])-5)<<16 | {'N':0,'E':1,'O':3}[fmt[1]]<<18 | (int(fmt[2])-1)<<20
def symbols(fmt):
    return int(fmt[0])+(fmt[1]!='N')+1+int(fmt[2])
def bitlist(value,fmt):
    d=int(fmt[0])
    data=[(value>>i)&1 for i in range(d)]
    parity=[] if fmt[1]=='N' else [(sum(data)^(fmt[1]=='O'))&1]
    return [0]+data+parity+[1]*int(fmt[2])
def expected(fmt):
    return bytes(v&((1<<int(fmt[0]))-1) for v in PAT)
def readback(io,fmt,b,short=False,q=None):
    status=io.r(4)
    cnt=io.r(8)
    obs=io.r(12)
    n=status & 65535
    if n>16 or status & 0xfff80000: raise ValueError(f'Bad instrument status {status:08x}')
    words=(n+3)//4
    rx=b''.join(io.r(16+4*i).to_bytes(4,'little') for i in range(words))[:n]
    expected_rx=expected(fmt)
    bit_ns=(obs&0xfffff)*20
    captured=(obs>>20)&127
    evidence=dict(rx_count=n,rx_hex=rx.hex(),rx_misaligned=sum(
        i>=8 or val!=expected_rx[i] for i,val in enumerate(rx)),frame_err=cnt&65535,
        parity_err=cnt>>16,bit_ns=bit_ns,status=f'{status:08x}',captured=captured,
        unaligned=(obs>>27)&1)
    if short: return evidence
    nbits=symbols(fmt)
    if not bit_ns or captured!=8*nbits or evidence['unaligned']:
        raise RuntimeError(f'Incomplete or unaligned TX waveform {evidence}')
    if bit_ns!=20*(17*q//256-q//256):
        raise ValueError(f'First TX bit length {bit_ns} does not match Q={q}')
    evidence.update(actual_baud=800e6/q)
    tx=sum(io.r(32+4*i)<<(i*32) for i in range((captured+31)//32))
    evidence.update(tx_serial_lsb_first=hex(tx),tx_bad_data=0,tx_bad_parity=0,tx_bad_framing=0,tx_local_errors=0)
    d=int(fmt[0])
    # Expand the measured serial stream using the sub-clock accumulator.
    # The FPGA checks each observed transition against this timebase.
    import bisect
    edges=[20*((16*k+1)*q//256-q//256) for k in range(captured)]
    for i,value in enumerate(PAT):
        bits=bitlist(value,fmt)
        decoded=[]
        for j,bit in enumerate(bits):
            pos=i*nbits+j
            evidence['tx_local_errors']+=int(((tx>>pos)&1)!=bit)
            # Exact integer center-of-bit sampling, with frame origins known.
            k=bisect.bisect_right(edges,edges[i*nbits]+(2*j+1)*500_000_000/b)-1
            decoded.append((tx>>k)&1 if k<captured else 1)
        evidence['tx_bad_data']+=int(decoded[1:1+d]!=bits[1:1+d])
        evidence['tx_bad_parity']+=int(fmt[1]!='N' and decoded[d+1]!=bits[d+1])
        evidence['tx_bad_framing']+=int(decoded[0]!=0 or not all(decoded[-int(fmt[2]):]))
    return evidence
def cases(sim):
    for kind in ('RATE','PAIR','WIRE'):
        name='phases' if kind=='RATE' else kind.lower()
        with (sim/('uart_'+name+'.csv')).open(encoding='utf-8-sig',newline='') as f:
            for row in csv.DictReader(f):
                b,fmt,p,d,frac,peer=[conv(row[k]) for k,conv in zip(
                    ('target','format','phase','div','frac','peer'),(int,str,int,int,int,int))]
                n=max(1,3125000//b)
                tick=min((n,n+1),key=lambda x:abs(3125000/x-b))
                yield kind,row,config(fmt,d,frac),(10**12+peer//2)//peer,61137+p*(5000*tick+1117)
    for strict in (False,True):
        yield 'STOP',dict(id='strict' if strict else 'legacy',target=115200,format='8N2',peer=115200,
                phase=0,div=26,frac=33 if strict else 0),config('8N2',26,33 if strict else 0,strict)|(1<<21),8680556,303137
def run(io,sim,emit):
    serial=io.r(0)>>16
    for kind,row,cfg,period,delay in cases(sim):
        short=kind=='STOP'
        b,peer,fmt,phase,d,frac=int(row['target']),int(row['peer']),row['format'],int(row['phase']),int(row['div']),int(row['frac'])
        io.w(0,cfg)
        io.w(4,period)
        io.w(8,delay-10000)
        serial=(serial+1)&65535
        for _ in range(200):
            busy=io.r(0)
            if not busy&1: break
        else: raise TimeoutError(row['id'])
        if busy>>16!=serial or io.r(48)!=cfg: raise ValueError('stale capture')
        obs=readback(io,fmt,peer,short,(1+d)*256+frac)
        obs.update(target=b,peer=peer,format=fmt,phase=phase,div=d,frac=frac,period_ps=period,start_ps=delay,seq=serial)
        if short:
            goal=('00020001','3c',7) if row['id']=='strict' else ('00000008',expected(fmt).hex(),0)
            match=(obs['status'],obs['rx_hex'],obs['frame_err'])==goal and not obs['parity_err']
            emit('STOP',row['id'],match,obs,'' if match else '8N1 peer vs 8N2 RX differs')
            continue
        diff=[f'{k} hw={obs[k]} sim={row[k]}' for k in (*COUNTERS,'bit_ns') if obs[k]!=int(row[k])]
        if obs['tx_local_errors']:diff.append('Local UART data stream differs')
        obs['clean']=obs['rx_hex']==expected(fmt).hex() and obs['status']=='00000008' and not any(obs[k] for k in COUNTERS[1:]) and not obs['tx_local_errors']
        if not obs['clean']: diff.append('Unexpected data or flags')
        emit(kind,row['id'],not diff,obs,' | '.join(diff))
