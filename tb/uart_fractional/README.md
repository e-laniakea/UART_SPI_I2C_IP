# UART 分数分频与双停止位定向仿真 / Fractional UART checks

在项目根目录执行 `python -B tb/uart_fractional/run.py`，从任意位置也可用脚本的完整路径。
需要 Python 3 和 Icarus Verilog，优先使用 `C:/iverilog/bin`，否则从 PATH 查找。
只有两套自检均通过才更新 [results.txt](results.txt)。复核本次运行时请同时检查脚本返回值为 0。

- `tb_uart_fractional` 从 APB 配置，观测 TXD、驱动 RXD、读回寄存器，不访问内部节点。检查复位值、保留位和读写掩码。时钟 50 MHz，D 为 CFG[15:0]，F 为 CFG[28:21]，平均每位时钟数为 `16 × (D + 1 + F/256)`。
- 259 组背靠背 8N1 发送，每组 4 或 16 帧，按理想累计周期的取整值逐拍比较 10720 位。D=0 时遍历全部 256 个 F，再测 (D,F) 为 (1,0)、(2,101)、(26,32)。数据 0x55 使每位和相邻帧边界均翻转。
- 552 组三帧接收覆盖 8N、8E、整数和分数分频。D=0 时扫全部 F，另在 D=12、F=144 检查对端位周期 ±2% 和 8 个起始相位。只有 CFG[31] 和 CFG[20] 同为 1 才检查第二停止位。缺少第二停止位时首帧丢弃，紧跟的两个完整帧应入队。检查字节、帧错、校验错计数、状态和写 1 清除。
- 另有 2 组帧中修改格式的测试。首帧按严格 8N2 开始，接收中改为 8E1，第二帧起始占用了首帧第二停止位。第二组在第二帧起始位中再次改为严格 8N2。每组均应只报 1 次帧错，并正确接收后续两帧。
- `tb_baud_max` 独立检查 D=65535、F=0 和 255 时各前 4 个 16 倍采样脉冲，逐拍排查提前、延后和多余脉冲。此项验证分频边界，不发送整帧。

以上是额外的数字 RTL 仿真，不能计作实板测试或真实外设结果。

## English

Run `python -B tb/uart_fractional/run.py` at the IP root with Python 3 and Icarus Verilog. The script looks in `C:/iverilog/bin` and then PATH. Check for exit code 0. Both tests must pass before [results.txt](results.txt) is refreshed.

- At 50 MHz the APB test reads back the reset value and writable mask. It checks TXD against an absolute timing calculation for 259 trains of consecutive 0x55 bytes (10720 bits). All 256 fractional settings are covered at D=0. Three additional 16-frame trains use (D,F) of (1,0), (2,101) and (26,32).
- The 552 three-frame RX sequences cover compatibility, strict second-stop rejection, recovery, status, counters and W1C. Delays drive RXD independently of the DUT. Cases include no parity and even parity, all F at D=0 and eight start phases at ±2% peer bit period at D=12, F=144.
- Two more sequences change the format after the first start. The first frame lacks its second stop. One sequence also changes the format during the second start. Both must report exactly one framing error and preserve the two subsequent bytes.
- A separate divider test checks every clock up to the fourth tick at D=65535, for F=0 and 255. These are RTL simulations only. Hardware results are tracked separately.
