"""Offline UART compatibility map and per-test browser. No web service needed."""
from pathlib import Path
from html import escape
import json
import re
import matplotlib
matplotlib.use('Agg')
from matplotlib import pyplot as plt
from matplotlib.patches import Rectangle

def plot(report,rows):
    font=Path('C:/Windows/Fonts/msyh.ttc')
    if font.exists():
        from matplotlib import font_manager
        font_manager.fontManager.addfont(str(font))
        plt.rcParams['font.family']=font_manager.FontProperties(fname=str(font)).get_name()
    plt.rcParams['axes.unicode_minus']=False
    fig=plt.figure(figsize=(13,8.85),dpi=150,facecolor='#f7f9fc')
    ax=fig.add_axes([0,0,1,1])
    ax.set(xlim=(0,100),ylim=(0,100))
    ax.axis('off')
    def label(x,y,s,size=10,c='#172f48',ha='left',bold=False):
        ax.text(x,y,s,ha=ha,va='center',color=c,fontsize=size,weight='bold' if bold else 'normal')
    teal='#0d766b'
    red='#b63d24'
    muted='#506781'
    rates=sorted(set(r['target'] for r in rows))
    formats=list(dict.fromkeys(r['format'] for r in rows))
    total=len(rows)
    failures=sum(r['result']=='MISMATCH' for r in rows)
    label(3,96,'UART 标称速率互通仿真',18,bold=True)
    label(97,96,'50 MHz   ·   16 倍采样   ·   分数分频',11,muted,'right')
    label(3,91.6,'每格对应一个标称速率和一种帧格式。任一相位出现收发数据、校验、帧或接收数量不符，即标为异常。',10,muted)
    label(3,87.5,f'样本一致  {total-failures} / {total}',11,teal,bold=True)
    label(23,87.5,f'出现异常  {failures} / {total}',11,red,bold=True)
    label(97,87.5,'横向按数据位分组，N / E / O 表示无 / 偶 / 奇校验，数字表示停止位数。',9.2,muted,'right')
    x0,dx,dy=31.4,2.39,3.18
    def x(j): return x0+j*dx+(j//6)*.5
    for i,w in enumerate(range(5,9)):
        label((x(i*6)+x(i*6+5))/2,82.6,f'{w} 数据位',10,ha='center',bold=True)
    for j,f in enumerate(formats):
        label(x(j),79,f[1:],8.7,muted,'center')
    for a,t in [(9.4,'标称波特率'),(19.7,'实发波特率'),(28.9,'偏差'),(97,'一致数')]:
        label(a,79,t,9.3,muted,'right')
    table={(r['target'],r['format']):r for r in rows}
    for i,b in enumerate(rates):
        y=75.65-i*dy
        group=[table[b,f] for f in formats]
        failed=sum(r['result']=='MISMATCH' for r in group)
        if i%2==0:
            ax.add_patch(Rectangle((2,y-1.53),96,3.06,color='white'))
        label(9.4,y,f'{b:,}',9.5,ha='right',bold=True)
        label(19.7,y,f"{group[0]['actual']:,.1f}",9.2,muted,'right')
        label(28.9,y,f"{group[0]['error_pct']:+.3f}%",9.2,red if failed else muted,'right')
        for j,r in enumerate(group):
            err=r['result']=='MISMATCH'
            ax.add_patch(Rectangle((x(j)-1.075,y-1.35),2.15,2.7,
                                   facecolor='#ffe3d8' if err else '#ccece4',lw=0))
            label(x(j),y,'×' if err else '·',11,red if err else teal,'center',True)
        label(97,y,f'{24-failed}/24',9.4,red if failed else teal,'right',True)
    label(3,7.1,'每相位双向各 8 帧。1200、2400、4800 各测 1 个相位，其余各测 4 个。TX 观察器已知帧起点，按对端标称位中心采样。',9.2,muted)
    label(3,3.9,'本图为额外的串口速率实验，不计入 UVM 组合或实板通过数。样本一致仅表示本次激励未见异常。',9.2,muted)
    fig.savefig(report/'uart_compatibility.png',dpi=150)
    plt.close(fig)

def render(report,data,meta):
    plot(report,data['RATE'])
    tests=meta['tests']
    coverage=(report/'rtl_coverage.txt').read_text(encoding='utf-8',errors='replace').split('BY INSTANCES')[0]
    code=' / '.join(re.search(r'^\s*'+label+r'\s+.*?(\d+\.\d)\s*$',coverage,re.M)[1]+'%'
                     for label in ('Stmts','Branches','Conditions','Transitions'))
    cards=''
    for key,desc in (
        ('UART','5–8 数据位 × 无/偶/奇校验 × 1/2 停止位 × 10 档速率。TX 按整数分频判定，RX 由标称对端驱动。'),
        ('SPI','主机 2304 组，从机 144 组。模式 0–3，双位序，8/16/32 位，片选保持或分离，每组 2 字。'),
        ('I2C','100 / 400 / 1000 kHz。108 组读写和重复起始，15 组异常或拉伸及恢复。')):
        name=key.lower()
        cards+=f'<article><b>{key} · {len(data[key]):,} 组通过</b><p>{desc}</p><a href="{name}.csv">明细 CSV</a>　<a href="{name}_matrix_tb.txt">日志</a>　<a href="{name}_bins.txt">覆盖点</a></article>'
    links=' '.join(f'<a href="{t["transcript"]}">{k}</a>' for k,t in tests.items())
    controls=''.join(f'<li><a href="negative_{k}.txt">{k}</a>　{escape(c["file"])}　<code>{escape(c["mutated"])}</code>　触发 <b>{c["tag"]}</b> {c["detections"]} 次</li>'
                     for k,c in meta['controls'].items())
    encoded=json.dumps(data,ensure_ascii=False,separators=(',',':')).replace('<',r'\u003c')
    total=sum(len(data[k]) for k in ['UART','SPI','I2C'])
    failed=sum(meta['rate_mismatches'].values())
    notes='，'.join(f'{int(k):,} 波特有 {v} 种' for k,v in meta['rate_mismatches'].items() if v)
    warnings='，'.join(f'{k} 有 {v["warnings"]} 条' for k,v in tests.items() if v['warnings'])
    page=f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>串行 IP 仿真结果</title>
<style>
*{{box-sizing:border-box}}body{{margin:0;background:#f3f6f9;color:#182f45;font:15px/1.7 "Microsoft YaHei",sans-serif}}
main{{max-width:1320px;margin:auto;padding:24px}}h1,h2{{line-height:1.25}}h1{{margin:6px 0 16px}}h2{{font-size:21px}}
a{{color:#00665f;text-underline-offset:3px}}.cards{{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:14px}}
article,section{{background:white;border:1px solid #dce5ea;border-radius:12px;padding:18px}}section{{margin:18px 0}}
article b{{color:#00665f;font-size:19px}}small{{color:#456177}}img{{width:100%;height:auto}}input,select,button{{font:inherit;border:1px solid #9cb3c5;border-radius:6px;padding:5px 9px;color:inherit;background:white;max-width:100%}}button:enabled{{cursor:pointer}}button:disabled{{opacity:.4}}
table{{border-collapse:collapse;font:13px/1.6 Consolas,monospace;white-space:nowrap;width:100%}}td,th{{text-align:right;padding:5px 10px}}td:first-child,th:first-child{{text-align:left;position:sticky;left:0;background:inherit}}
thead tr{{background:#153b54;color:white}}tbody tr{{background:white}}tbody tr:nth-child(even){{background:#f1f6f9}}
tbody tr.bad{{background:#ffe6dc;color:#9d3215}}.alert{{color:#a63415}}.tools{{display:flex;gap:10px;flex-wrap:wrap;align-items:center;margin:12px 0}}.links a{{display:inline-block;margin:4px 12px 4px 0}}
</style><main>
<small>ModelSim SE-64 10.5　/　UVM 1.2　/　50 MHz　/　{meta['finished']}</small>
<h1>串行 IP 仿真结果</h1>
<p>原有 7 个定向测试台及 1 个子系统 UVM 测试通过。新增 3 个 UVM 测试执行 <b>{total:,} 个唯一组合</b>，均通过。该数量只统计列出的交叉组合，未计入实板测试。</p>
<div class="cards">{cards}</div>
<section><h2>分数分频与标称速率</h2>
<p class="alert"><b>504 个速率与格式组合中有 {failed} 个出现异常。</b> {notes}</p>
<p>单独运行普通 SystemVerilog 测试台，比较外部标称对端与实际收发。每条 TX 边沿均核对，实发速率按平均分频值计算。连续 8N1 输入时，兼容模式收到 8 字节，严格 8N2 模式检出 7 次帧错误，仅保留末字节。</p>
<a href="uart_compatibility.png"><img src="uart_compatibility.png" alt="速率和帧格式互通结果"></a>
<div class="links"><a href="uart_rates.csv">504 组汇总</a><a href="uart_phases.csv">逐相位记录</a><a href="uart_rate_probe_tb.txt">原始日志</a></div>
</section>
<section><h2>逐项检查</h2>
<div class="tools"><select id="suite"><option value="RATE">UART 速率实验</option><option>UART</option><option>SPI</option><option>I2C</option></select>
<input id="query" aria-label="筛选记录" placeholder="如 8E2 或 div=5 mode=3" size="26"><label><input type="checkbox" id="bad"> 仅异常</label>
<button id="prev">上一页</button><button id="next">下一页</button><span id="status"></span></div>
<div style="overflow:auto"><table id="table"></table></div><p id="help"></p></section>
<section><h2>复核范围和原始记录</h2>
<p>按源文件合并原有 8 台及新增 3 台 UVM 的语句、分支、条件、状态转换覆盖率分别为 {code}。原有子系统 UVM 的 100% 仅描述 APB 槽位、读写、中断和定义的交叉。仿真警告中，{warnings}，来自旧测试台未连接的输出端口。</p>
<p>在独立工作库临时改变 RTL，每个变体都必须触发预期错误。这些预期报错不计入正常回归，次数按错误消息统计。</p><ul>{controls}</ul>
<div class="links"><a href="summary.json">运行摘要</a><a href="sources.csv">源文件 SHA-256</a><a href="rtl_coverage.txt">代码覆盖率</a><a href="rtl_byfile.txt">逐文件报告</a><a href="build.txt">编译记录</a></div>
<div class="links">{links}</div></section></main>"""
    page+='<script>const data='+encoded+';\n'+JS+'</script></html>'
    (report/'index.html').write_text(page,encoding='utf-8')

JS=r"""
const el=id=>document.getElementById(id);
let page=0;
const notes={
 RATE:'clean 为双向均无异常的相位数。rx_count 是入 FIFO 的字节数，rx_misaligned 是按接收次序对比出现的不一致数，存在丢帧时会包含位置偏移。TX 按标称速率采样，帧起点已知。多类错误可能重叠。',
 UART:'bit_cycles、tx_frame_cycles、tx_stop_cycles 均以 50 MHz 周期计。rx_baud 为独立对端速率。parity_faults、frame_faults 是已检出的注入错误。skew_ppm 是正负频偏幅度。',
 SPI:'M 为 DUT 主机，S 为 DUT 从机。half、setup、tail 以 50 MHz 周期计。主机 DIV 0/1/2 的外部时钟相同。从机 div 表示对端时钟设置。',
 I2C:'地址为十进制。时长单位为 20 ns。RS 先写 2 字节再重复起始读。异常行的计数含恢复传输，err 为故障阶段状态，周期取恢复传输。'
};
function show(reset){
 if(reset)page=0;
 const key=el('suite').value,rows=data[key],cols=Object.keys(rows[0]);
 const tokens=el('query').value.trim().toLowerCase().split(/\s+/);
 el('bad').disabled=key!=='RATE';
 const visible=rows.filter(r=>{
   if(key==='RATE' && el('bad').checked && r.result!=='MISMATCH')return false;
   const line=cols.map(k=>k+'='+r[k]).join(' ').toLowerCase();
   return tokens.every(t=>t.includes('=')?line.split(' ').includes(t):line.includes(t));
 });
 const n=25,start=page*n,end=Math.min(visible.length,start+n);
 el('prev').disabled=!page;el('next').disabled=end===visible.length;
 el('status').textContent=(visible.length?start+1:0)+'–'+end+' / '+visible.length;
 el('help').textContent=notes[key];
 const table=el('table');table.replaceChildren();
 const tr=table.createTHead().insertRow();
 for(const k of cols){const c=document.createElement('th');c.textContent=k;tr.appendChild(c)}
 const tbody=table.createTBody();
 for(const row of visible.slice(start,end)){
   const line=tbody.insertRow();if(row.result==='MISMATCH')line.className='bad';
   for(const k of cols)line.insertCell().textContent=row[k];
 }
}
el('prev').onclick=()=>{page--;show(false)};
el('next').onclick=()=>{page++;show(false)};
el('suite').onchange=()=>{el('query').value='';show(true)};
el('bad').onchange=el('query').oninput=()=>show(true);show(true);
"""
