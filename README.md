# mali-root-termux

从**纯 Termux（普通 app 用户 uid、无 adb shell、无预先 root）** 触发 CVE-2023-6241（Mali Bifrost GPU JIT grow/free 竞态）提权，并在成功后**自动部署并启动 `ionx-core` daemon** 的单文件加载器。

目标设备：HONOR Play3（ASK-AL00x，内核 4.14.116，Mali Bifrost r18p0）。偏移与原语参数只对这一具体内核 build 负责。

## 输出与使用体验

提权成功后：

- 自动部署内嵌的 `ionx-core` 二进制到 `/data/local/tmp/.ionx` 并启动 daemon，监听 **`/data/local/tmp/.ionxsock`**（默认路径与 ghostlock 完全一致，协议向后兼容）。
- 因此 Termux 里**已有的 `sudo`（termux-sudo + `ionx-su` shim）和 `~/ionx`** **无需任何额外配置即可直接使用**。
- 提权 loader 进程随后干净退出（返回码 0）。同时会留下一个 **`gpu-root-keeper`** 常驻进程（只 `pause()` 不占 CPU），用于永久持有 GPU kctx/物理页，保证 SELinux `permissive_map` 的 ebitmap 链指向的物理页**绝不释放**。

## 严格安全前提（必读！）

1. **只能在干净 boot、且没有任何其它 root 补丁在跑时运行。**
   - **绝不可与 `ghostlock-play3`（ionstack）在同一个 boot 里叠加运行。**
   - 两者都会改写 `policydb.permissive_map` 指针。本 loader 会覆盖指向自己的 drain 页 ebitmap，而另一方若再覆盖或释放其指针页，会造成内核读取已释放内存（use-after-free）导致 **kernel panic / 随机损坏**。
   - 正确切换方式：换 root 方案前先**重启手机**回到干净状态。
2. **运行中不要手动 `kill` `gpu-root-keeper` 进程**（进程名可通过 `ps` 查看）。它持有的物理页正是 SELinux `policydb.permissive_map` 正在引用的页；强杀它后页被回收，内核 SELinux 子系统下次访问 `permissive_map` 时可能崩溃。如需清理，**直接重启手机**（所有修改都是纯内存补丁，重启即彻底还原）。
3. 竞态利用本身带有概率性，极端失败路径下有触发内核异常/重启的小概率（与纯研究版相同）。请确保重要数据已保存、电量充足。

## 构建（在 Linux 主机上交叉编译）

依赖：Android NDK（默认 `/opt/android-ndk`，可用 `NDK_ROOT` 覆盖）、make、git。

仓库以 git submodule 方式引用 [`ionx-core`](https://github.com/XSlimeWazReal/ionx-core)（`vendor/ionx-core`）：

```bash
git clone --recursive https://github.com/XSlimeWazReal/mali-root-termux.git
# 若已经 clone 过但没带 submodule：
git submodule update --init vendor/ionx-core

make            # 产出单文件 build/mali-root-termux（ARMv7 32-bit 静态 ELF，内嵌 64-bit ionx-core）
```

构建细节：
- `vendor/ionx-core/src/ionx_core.c` 编译为默认 socket `/data/local/tmp/.ionxsock` 的 daemon 二进制，通过 `.incbin` 内嵌进 loader（`src/embedded_ionx.S`）。
- `src/pte_child.c`（页表探测子进程逻辑）用 `-Dmain=pte_child_main` 单独编译后与 `src/main.c` 链接成**一个可执行文件**。运行时子进程通过 `fork` + `execl("/proc/self/exe", ..., "--internal-child")` 启动，因此**单文件运行不需要外部 `pte_child` 二进制文件**。

## 在纯 Termux 中运行（无 adb shell 参与执行）

1. 手机**重启后（干净状态）**，打开 Termux（保持 Termux 在前台/亮屏，减少后台内存回收或 lmkd 干扰）。
2. 把 `mali-root-termux` 二进制放进 **Termux 自己的 home 目录**运行（**不要直接在 `/data/local/tmp` 里执行**：`/data/local/tmp` 是 `shell_data_file` 标签，在原生 SELinux `Enforcing` 下普通 app 没有 `execute` 权限；Termux home 是 `app_data_file` 标签，允许执行）。

   例如二进制在 `/data/local/tmp/mali-root-termux`（权限已设为 0644 以上可读）时，在 Termux 里执行：
   ```bash
   cp /data/local/tmp/mali-root-termux ~/mali-root-termux
   chmod 755 ~/mali-root-termux
   ~/mali-root-termux
   ```
   （直接 `cp` 只需要读源文件的权限，Termux 有权限读取 `/data/local/tmp` 中 0644/0755 的文件。）

3. **默认参数**（已按真机验证最优值设置）：
   - 尝试次数 `attempts = 30`（拿到 root 立即停止）
   - 起始延时 `base_us = 165`（微秒），步长 `step = 3`（`165, 168, 171, 174 ...` 覆盖已验证的 165us 与 174us 命中点，也可手动 `./mali-root-termux 30 165` 及环境变量 `ONYX_STEP=3` 覆盖）
   - **关于开机稳定性保护（Termux 实测行为）**：源码内置“`uptime <= 15min` 或 `loadavg >= 8` 时等待”的逻辑，但在 **Termux 普通 app 身份下 `/proc/uptime` 和 `/proc/loadavg` 本身不可读（Permission denied）**，此时源码按“读不到就不阻塞”处理而**直接开始运行**。因此在 Termux 里请**自行等开机满 15 分钟、系统空闲后再运行**（刚开机内存风暴期做物理扫描 wild 页风险较高）；若在内核启动早期想强制等待，可将 `/proc/uptime` 可读的环境改好，或手动晚些再执行。
4. 看到 `ionx-core daemon` 就绪、`id` 返回 `uid=0(root)` 且 loader 退出后，在 Termux 里直接敲：
   ```bash
   sudo id
   # 或
   sudo
   # 或旧客户端
   ~/ionx -c id
   ```
5. 如需重启 `ionx-core` daemon，用 `sudo` 执行 `ionx-corectl` 或直接杀掉 `.ionx` 重启均可——`ionx-core` 进程本身与 `permissive_map` 页是**解耦**的，重启它不会导致 SELinux 崩溃（只有 `gpu-root-keeper` 不能杀）。

## 相比研究版 `final65` 的关键改造

- 去掉硬编码 `if (uid != 2000)` 限制，改为校验读到的 `cred` uid 等于进程自身 `getuid()`，支持 Termux 等任意普通 app uid 起始。
- **彻底去掉 `/proc/self/pagemap` 依赖**：普通 app 读 `pagemap` 拿不到真实 PFN（Linux 4.2+ 限制），原版那次 `pagemap` 定位常驻页在 app 下会把 `permissive_map` 指错导致 panic。改为：
  - 沿用 `final64/65` 已验证的“GPU drain 页写 marker + 物理内存扫描定位 `scratch`”作为 `permissive_map` 的 ebitmap 存储（不依赖 pagemap）；
  - 由 fork 出的 `gpu-root-keeper` 进程（不 exec、保持 `mali_fd` 打开、忽略常见终止信号、永久 `pause`）持续持有该 GPU kctx，使 drain region 物理页永不释放回系统。
- **子进程内嵌**：不再依赖外部 `/data/local/tmp/pte_child2`，改为单文件自 exec `--internal-child`。
- **CPU 亲和性回退**：优先 pin CPU0（保证页分配落同一 CPU PCP 链表），若因 app cpuset 限制无法绑 CPU0，自动回退选择其它可用 CPU。
- **对接 `ionx-core` 而非私有 TCP daemon**：不再自己实现监听 4322 端口的临时 shell 守护进程，而是启动标准 `ionx-core`（支持 socket 0666、真实退出码、stop/ping 协议、与 termux-sudo 现有配置无缝兼容）。

## License / Provenance

研究代码，仅供自有设备授权测试。`ionx-core` 组件遵循其仓库的 Apache-2.0 / GPL-3.0-or-later 许可。

## 真机验证记录（2026-12-27）

在荣耀 Play3 上，重启回**干净的原生 SELinux `Enforcing`** 后，通过 Termux 普通 app 用户（`uid=10199`、`u:r:untrusted_app_27`、`Seccomp: 2`）运行本 loader：

- **无需任何 adb shell / 预先 root**，一次命中（`a0`）拿到 `uid=0(root)` 与全 capabilities（`CapEff = ffffffffffffffff`），`policydb.permissive_map` + AVC permissive 生效（实测能读取 `/data/system/packages.xml` 等 root 私有文件）。
- 自动启动的 `ionx-core` daemon 监听 `/data/local/tmp/.ionxsock`，Termux 原有的 **`sudo id` 直接返回 `uid=0(root)`**（退出码 0）。
- **`Seccomp: 0` 已实测验证**（2026-12-27）：loader 在启动 daemon 前清掉自身 `TIF_SECCOMP` 并把 `seccomp.mode` 写 0，日志显示 `flags=400800 mode_before=2 w1=0 w2=0 PR_GET_SECCOMP=0`。Termux 普通 app 进程本身仍是 `Seccomp: 2`，但通过 `sudo` 得到的 root shell 是 `Seccomp: 0` 且 `CapEff=ffffffffffffffff`；在 root shell 里用 Python 实测 `os.setgid(0); os.setuid(0)` 成功（`0 10199` → `0 0`），此前会被 zygote seccomp 以 SIGSYS 杀掉。

### Termux 自举过程中攻克的关键差异点

1. **`/proc` 的 `hidepid=2` 与权限隔离**：app 无法读取 `/sys/fs/selinux/enforce`、`/proc/uptime`、`/proc/loadavg`（首次运行时），loader 对此容错直接执行。
2. **zygote app seccomp 拦截 `setuid`/`setgid`**：app 的 seccomp filter 对 `setuid`(23/213)、`setgid`(214/46) 等返回 **TRAP（SIGSYS）**，原 exploit 的 `setuid(0)` 会在进内核前被杀（shell 下 `Seccomp: 0` 不会遇到）。
   - 实测探测发现 **`setresuid32`（syscall 号 `208`）不在 zygote app seccomp 黑名单中**（策略只列了 `setresuid16(164)`，漏了 32 位版本）。loader 改用 `syscall(208, 0, 0, 0)` 触发 `commit_creds -> hkip_update_xid_root` 完成 HKIP root 位更新（gid 保持原值不影响权限，capabilities 随后由物理写补齐）。
3. **防止清理/退出阶段的内核崩溃（真机两次 panic 复盘）**：
   - 持有伪造 PTE 的子进程若退出（`do_exit`/`exit_mmap`），内核会把伪造 PTE 指向的他人页 `mapcount` 扣成负数，报 `Bad page map`/`Bad page state` 并破坏 buddy 链表。因此子进程被设计为**永生**（EOF/`Q`/异常均永久 `pause()`），父进程不 `kill` 它。
   - `mali_fd` 关闭若导致 kctx `f_count` 归零会触发 `kbase_destroy_context` 崩溃；loader 在关闭 fd 前 fork keeper 子进程永久持有 fd。

### 当前版本已知的保留进程与限制

- **以下进程绝对不要手动杀**（杀任一都可能导致内核崩溃）：
  - `gpu-root-keeper` 和 `mali-keeper`（持有 `permissive_map` 的 ebitmap 物理页与 kctx）；
  - 名字为 `ionx-child` 的休眠进程（页表里留着伪造 PTE，退出析构会触发 `Bad page map`；它们处于 `pause()` 不占 CPU）。
  - 想彻底清理时**直接重启手机**即可，纯内存补丁全部还原。
- **`Seccomp: 0` 支持（已加入）**：loader 在拉起 `ionx-core` daemon 之前，利用已定位的自身 `task_struct` 先清掉 `thread_info.flags` 中的 `TIF_SECCOMP`（bit 11）、再将 `seccomp.mode`（`task+0x890`）置 `0`（严格按此顺序，避免 `__secure_computing` 的 `BUG()`）。此后 fork/exec 出的 `ionx-core` daemon 及其所有子 shell 的 `Seccomp` 均为 `0`（`grep Seccomp /proc/self/status` 验证）。
