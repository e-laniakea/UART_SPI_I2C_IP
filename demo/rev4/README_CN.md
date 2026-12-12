# 串行 IP 第四版实测

仓库提供[实测明细](../measurements/comparison.csv)和[位流摘要](../measurements/images.csv)。本地编译和下载后可用[独立脚本](../STANDALONE.md)复核本机采集的串口记录。

可用 `python -B demo/rev4/check_baseline.py` 在临时目录复现两组旧 RTL 异常，并逐字节核对用例表。

2026-12-12 · XC7A35T-FGG484-2 · 50 MHz · Vivado 2022.2 · ModelSim 10.5 / UVM 1.2 · [English](README.md)

## 修改与复现

UART 在 16 倍过采样的计数 7 或 8 已取得两个高票时立即退出假起始。原例中距有效起始 324 拍的两拍毛刺会把 `55` 读成 `D5`，或漏掉 `FF`。现在这两个字节均正确。五种分频和小数设置交叉 8N1、8N2、7E1、8O2、毛刺宽度及提前量和连续两帧，[原版 258/360 异常](../../results/rev4/uart_old/cases.csv)，新版 0/360。

I²C 使用滤波后总线的高相结束边沿完成该位，跟随短高相和共同 ReSTART。10 对分频覆盖地址前两位、写数据、读应答的仲裁和双方互换，以及共同读取、重复起始。检查输家释放、双方错误码、从机数据、重复时钟和 STOP。[原版 78/100 异常](../../results/rev4/mix_old/cases.csv)，新版 0/100。保留五个核和子系统的外部端口、寄存器及原 SPI 功能。

## 逐拍和速率检查

| IP | UVM | 35T | WNS / WHS (ns) | Image manifest & comparison |
|---|---|---|---|---|
| UART | [360](../../results/rev4/uart/cases.csv) | 3 × 2,035,746 | +5.558 / +0.085 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |
| I²C | [100](../../results/rev4/mix/cases.csv) | 3 × 520,476 | +4.086 / +0.077 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |
| UART RATE | [2,186](../../results/bus_matrix/) | 2,186 | +3.039 / +0.081 | [SHA-256](../measurements/images.csv) · [CSV](../measurements/comparison.csv) |

前两行各有三轮正向比较，板上所有用例的差异计数均为零。另有一轮每例翻转一个期望位，分别检出 360 和 100 处故意错误。串口只传输控制、状态和计数；比较器在 FPGA 内按仿真轨迹逐拍核对端口。速率组单独核对 1,800 个速率/相位组合、192 同速、192 速差和 2 项停止位模式。对端由逻辑产生，COM8 只作 115200 的控制链路。这不代表电脑串口能在每个测试波特率下可靠接收。

[总线详细对照](../measurements/bus_comparison.csv) 含 240 UART、2,728 SPI、171 I²C。其中 2,811 项为原矩阵，328 项为边界。另测子系统 20 项、Flash 的 8 个分频、EEPROM 的 12 种长度与速率及同轮 3 次 8,192 字节只读比对。100/400/1,000 kHz 三段 CRC32 均为 `A2973F38`，差异为零。EEPROM 从当前地址读，跨轮起始位置可能不同。双主机、毛刺和错误注入采用板内激励，不能替代外部多主机和信号完整性测试。

单独综合的 [6 个顶层](../../results/hardware_metrics.csv) 基于 xc7a35tcpg236-1、100 MHz。子系统 2,397 LUT、1,353 FF，WNS/WHS 为 +2.353/+0.130 ns。[网表注错](../../results/fsm_netlist.txt) 共 294 次单比特翻转全部恢复。基础 8 个测试台合并覆盖为 852/911 语句、499/536 分支、26/26 状态、41/60 转移。注错链路是网表仿真。

## 复跑

[独立脚本](../STANDALONE.md)支持 `uart`、`mix`、`rate` 三个实测镜像。另运行 `python -B scripts/run_bus_matrix.py` 和 `python -B scripts/run_bus_edges.py` 可重跑完整协议矩阵及边界仿真。其余六个镜像的结果收录在实测表中。
