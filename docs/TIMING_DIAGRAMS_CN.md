# UART_SPI_I2C_IP · 接口时序

[首页](../README_CN.md) · [English](TIMING_DIAGRAMS.md) · [架构](do254/HDD_ARCHITECTURE_CN.md) · [回归记录](../results/regression.txt)

APB 地址为外设内偏移，集成顶层需加基址：UART 000、SPI 主 100、SPI 从 200、I²C 主 300、I²C 从 400。串行字段非系统时钟比例。M/S 表示主/从，开漏 `oe_n=0` 拉低，`1` 释放；所有驱动均释放后总线才能回高。

**读图方法。** 逐拍图 Cn 表示第 n 个上升沿采样、寄存器更新前的值，最左刻度为第一格。Cn 引起的寄存器变化在 Cn+1 可见。示意图压缩时间，不表示电气限值。X 表示忽略或未指定，Z 为高阻。载荷与地址用十六进制，计数用十进制。

`err_status`、`err_clr_p`、`os_cnt` 和 `rxd_sync` 是内部观察点，不是额外引脚。S / Sr / P 为起始、重复起始、停止；A / N 表示应答和非应答。`SDA owner` 指负责该时隙的一方，发送 1 时仍须释放线路。

## 图表索引

- [APB-01 · 写配置后立即读回](#apb-01)
- [APB-02 · 读取与错误响应](#apb-02)
- [APB-03 · 空读中断与写一清除](#apb-03)
- [UART-01 · 发送一个 8N1 字节](#uart-01)
- [UART-02 · 三点多数表决](#uart-02)
- [UART-03 · 校验位与双停止位](#uart-03)
- [UART-04 · 错误帧与 Break](#uart-04)
- [SPI-01 · SPI 模式 0 全双工](#spi-01)
- [SPI-02 · SPI 模式 1 全双工](#spi-02)
- [SPI-03 · SPI 模式 2 全双工](#spi-03)
- [SPI-04 · SPI 模式 3 全双工](#spi-04)
- [SPI-05 · 连续片选与三态释放](#spi-05)
- [I2C-01 · 起始、数据与停止](#i2c-01)
- [I2C-02 · 主机写一个字节](#i2c-02)
- [I2C-03 · 重复起始读取寄存器](#i2c-03)
- [I2C-04 · 从机时钟延展](#i2c-04)
- [I2C-05 · 区分 NACK、仲裁丢失与超时](#i2c-05)

## APB-01

**写配置后立即读回** · 逐拍仿真 · [WaveJSON](timing/src/apb-01.json) · [SVG](timing/svg/apb-01.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-01 · 写配置后立即读回](timing/svg/apb-01.svg)

C5 建立 CFG 写访问，C6 写入 00030001。保持 PSEL，C7 拉低 PENABLE 发起读，C8 读回新配置。

## APB-02

**读取与错误响应** · 逐拍仿真 · [WaveJSON](timing/src/apb-02.json) · [SVG](timing/svg/apb-02.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-02 · 读取与错误响应](timing/svg/apb-02.svg)

C8 读 CFG。偏移 30 未映射，在 C10 访问完成时采样 PSLVERR，而不是建立阶段；忽略报错的返回数据。C11 开始写访问。

## APB-03

**空读中断与写一清除** · 逐拍仿真 · [WaveJSON](timing/src/apb-03.json) · [SVG](timing/svg/apb-03.svg)

`uart_apb_top · APB3 · 32 bit`

![APB-03 · 空读中断与写一清除](timing/svg/apb-03.svg)

偏移 14 写 80 使能错误中断。C14 空读 RX_DATA 返回零；C16 下溢位置位。C18 向 ERR_CLR 写 20，C19 内部清除脉冲生效，C20 中断已撤销。

## UART-01

**发送一个 8N1 字节** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/uart-01.json) · [SVG](timing/svg/uart-01.svg)

`TX_DATA=0xA5 · 8N1 · LSB first`

![UART-01 · 发送一个 8N1 字节](timing/svg/uart-01.svg)

每格一个位时间，不是一个系统时钟。起始位拉低，随后低位先发，停止位与空闲均为高。写 TX FIFO 只是排队，不能把写入时刻当作起始沿。

## UART-02

**三点多数表决** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/uart-02.json) · [SVG](timing/svg/uart-02.svg)

`uart_rx · ST_DATA · 16×`

![UART-02 · 三点多数表决](timing/svg/uart-02.svg)

按 tick_16x 事件展开。同步线在计数 7 短暂拉低；6、7、8 三点得到 1、0、1，数据状态在 15 移入判定值 1。停止位在 8 判定。

## UART-03

**校验位与双停止位** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/uart-03.json) · [SVG](timing/svg/uart-03.svg)

`TX_DATA=0x37 · 7E2 / 7O2`

![UART-03 · 校验位与双停止位](timing/svg/uart-03.svg)

37 有五个 1，偶校验补 1，奇校验补 0。发送两个停止位不等于接收强制检查两个；严格接收需同时置 CFG[31] 和 CFG[20]。

## UART-04

**错误帧与 Break** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/uart-04.json) · [SVG](timing/svg/uart-04.svg)

`uart_rx · 8E1 · independent examples`

![UART-04 · 错误帧与 Break](timing/svg/uart-04.svg)

三例分别从无错误开始，数据区压缩为字节。校验失败不入队；第一停止位为低报帧错误。全零且持续低还会报 Break，等待线路回高。

## SPI-01

**SPI 模式 0 全双工** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/spi-01.json) · [SVG](timing/svg/spi-01.svg)

`CPOL=0 · CPHA=0 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-01 · SPI 模式 0 全双工](timing/svg/spi-01.svg)

上升沿采样，下降沿切换。第一个前沿之前 D7 已须有效。

## SPI-02

**SPI 模式 1 全双工** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/spi-02.json) · [SVG](timing/svg/spi-02.svg)

`CPOL=0 · CPHA=1 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-02 · SPI 模式 1 全双工](timing/svg/spi-02.svg)

下降沿采样，上升沿切换。第一个前沿送出 D7。

## SPI-03

**SPI 模式 2 全双工** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/spi-03.json) · [SVG](timing/svg/spi-03.svg)

`CPOL=1 · CPHA=0 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-03 · SPI 模式 2 全双工](timing/svg/spi-03.svg)

下降沿采样，上升沿切换。第一个前沿之前 D7 已须有效。

## SPI-04

**SPI 模式 3 全双工** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/spi-04.json) · [SVG](timing/svg/spi-04.svg)

`CPOL=1 · CPHA=1 · MSB first · MOSI=0x96 · MISO=0x3D`

![SPI-04 · SPI 模式 3 全双工](timing/svg/spi-04.svg)

上升沿采样，下降沿切换。第一个前沿送出 D7。

## SPI-05

**连续片选与三态释放** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/spi-05.json) · [SVG](timing/svg/spi-05.svg)

`cs_hold=1 · mode 0 · 8 bit`

![SPI-05 · 连续片选与三态释放](timing/svg/spi-05.svg)

提前装入两侧发送 FIFO。跨字节保持片选有效；仅当 spi_miso_oe_n 为低时驱动引脚。原始片选拉高立即释放。Z 指外部引脚，不是 spi_miso_o 本身。

## I2C-01

**起始、数据与停止** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/i2c-01.json) · [SVG](timing/svg/i2c-01.svg)

`open drain · first bit = 1`

![I2C-01 · 起始、数据与停止](timing/svg/i2c-01.svg)

SCL 高时 SDA 下降产生 START。主机先拉低 SCL，保持 SDA 后再释放首位。省略中间数据位；SCL 高时 SDA 上升才是 STOP。

## I2C-02

**主机写一个字节** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/i2c-02.json) · [SVG](timing/svg/i2c-02.svg)

`address 0x52 · TX_DATA: 05A4 → 0C3C`

![I2C-02 · 主机写一个字节](timing/svg/i2c-02.svg)

A4 为七位地址 52 左移并附写方向位。每个第九时钟主机释放 SDA，从机拉低应答。第二条命令写 3C 并请求 STOP。

## I2C-03

**重复起始读取寄存器** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/i2c-03.json) · [SVG](timing/svg/i2c-03.svg)

`address 0x52 · register 0x20 · data 0xD1`

![I2C-03 · 重复起始读取寄存器](timing/svg/i2c-03.svg)

依次下发 05A4、0420、05A5、1A00。Sr 不释放总线即切到读；从机返回 D1。主机在第九时钟释放 SDA 表示 NACK，再发 STOP。RX FIFO 非空后读 RX_DATA。

## I2C-04

**从机时钟延展** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/i2c-04.json) · [SVG](timing/svg/i2c-04.svg)

`stretch_en=1 · waiting for slave TX data`

![I2C-04 · 从机时钟延展](timing/svg/i2c-04.svg)

主机已释放 SCL，从机仍在拉低等候 TX 数据。写入后从机取走该字并释放，两侧都释放后时钟才能回高。可配置 TIMEOUT 限制等待。

## I2C-05

**区分 NACK、仲裁丢失与超时** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/i2c-05.json) · [SVG](timing/svg/i2c-05.svg)

`I2C master · independent cases · TIMEOUT > 0`

![I2C-05 · 区分 NACK、仲裁丢失与超时](timing/svg/i2c-05.svg)

三例独立展示：未获应答且配置遇 NACK 停止、发送 1 被对端拉低、SCL 低超时。仲裁丢失后等待对端完成。写一清除错误并不能强迫外部引脚回高。

## 编辑与重新渲染

可用 WaveDrom Editor 打开任一[源文件](timing/src/)，保存为不含注释的标准 JSON。在仓库根目录执行以下命令生成白底独立 SVG。需要 Python 3.9+、可信的 Windows WaveDrom Editor 3.5.0（内含 JS）和 Chrome 或 Edge。自定义浏览器路径用 `WAVEDROM_BROWSER` 指定，不需要 npm 安装。

```powershell
.\scripts\render_timing.ps1 -Editor 'C:\Tools\WaveDrom\wavedrom-editor.exe'
```

将示例路径换成本机程序路径。修改后同时保存 JSON 与 SVG。脚本仅重绘图形，不会自动运行 RTL 仿真或改写图注。
