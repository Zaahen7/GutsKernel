# 🧪 Optimization patches

This folder contains the kernel optimization patches that the **GutsKernel** build workflow applies on top of the Samsung kernel source for the **Galaxy A35 5G (SM-A356E)**.

Most of them are small, well-known changes taken from the Android custom-kernel community (credited in each section). They tune the CPU scheduler, memory handling, the F2FS filesystem, networking and power management, and they reduce useless kernel log noise.

## How they are applied

The patches are applied by the `modify-kernel` action when the workflow input **"Apply kernel optimization patches"** is enabled:

```bash
cd "$KERNEL_DIR"
for patch in patches/*.patch; do
  patch -p1 < "$patch"      # the build stops if any patch fails
done
```

- They are applied in **alphabetical order** (the order of the table below).
- Every patch is independent: no patch depends on another one.
- If **one** patch fails to apply, the **whole build fails**. If a patch doesn't fit a kernel branch, fix it or remove it from this folder.
- They are only applied when the input is enabled. The result is reported in the `kernel-info.txt` inside the flashable ZIP (`Optimization Patches: YES/NO`).

> The BBRv3 backport is **not** in this folder. It lives in `.github/actions/modify-kernel/` and is controlled by its own workflow input.

## Summary

| # | Patch | Area | What it changes |
|---|---|---|---|
| 1 | [`adjust_cpu_scan_order.patch`](#1-adjust_cpu_scan_orderpatch) | Scheduler | Skips re-checking the target CPU first when looking for an idle CPU |
| 2 | [`avoid_extra_s2idle_wake_attempts.patch`](#2-avoid_extra_s2idle_wake_attemptspatch) | Power management | Wakes from s2idle only once |
| 3 | [`clear_page_16bytes_align.patch`](#3-clear_page_16bytes_alignpatch) | arm64 / memory | Aligns `clear_page()` to 16 bytes |
| 4 | [`disable_cache_hot_buddy.patch`](#4-disable_cache_hot_buddypatch) | Scheduler | Disables the `CACHE_HOT_BUDDY` feature |
| 5 | [`f2fs_enlarge_min_fsync_blocks.patch`](#5-f2fs_enlarge_min_fsync_blockspatch) | F2FS | `DEF_MIN_FSYNC_BLOCKS` 8 → 20 |
| 6 | [`f2fs_reduce_congestion.patch`](#6-f2fs_reduce_congestionpatch) | F2FS | Congestion wait timeout 20 ms → 6 ms |
| 7 | [`file_struct_8bytes_align.patch`](#7-file_struct_8bytes_alignpatch) | VFS | Aligns `struct file` to 8 bytes |
| 8 | [`increase_sk_mem_packets.patch`](#8-increase_sk_mem_packetspatch) | Networking | Default socket buffer packets 256 → 1024 |
| 9 | [`optimise_memcmp_noneon_a35.patch`](#9-optimise_memcmp_noneon_a35patch) | arm64 / lib | Rewrites `memcmp()` in assembly (no NEON) |
| 10 | [`reduce_cache_pressure.patch`](#10-reduce_cache_pressurepatch) | Memory / VFS | `vfs_cache_pressure` 100 → 50 |
| 11 | [`reduce_freeze_timeout.patch`](#11-reduce_freeze_timeoutpatch) | Power management | Freeze timeout 20 s → 1 s, locked |
| 12 | [`reduce_gc_thread_sleep_time.patch`](#12-reduce_gc_thread_sleep_timepatch) | F2FS | Urgent GC sleep time 500 ms → 50 ms |
| 13 | [`scaling_min_freq_limit_a35x.patch`](#13-scaling_min_freq_limit_a35xpatch) | CPUfreq | Adds a `scaling_min_freq_limit` sysfs node |
| 14 | [`silence_irq_cpu_logspam.patch`](#14-silence_irq_cpu_logspampatch) | Logging | Silences "IRQ no longer affine" warnings |
| 15 | [`silence_system_logspam.patch`](#15-silence_system_logspampatch) | Logging | Drops `healthd`/`logd`/`dashd` kmsg spam |

---

## Scheduler

### 1. `adjust_cpu_scan_order.patch`
- **File:** `kernel/sched/fair.c`
- **Change:** in `select_idle_capacity()`, the scan loop now starts at `target + 1` instead of `target`.
- **Why:** `select_idle_sibling()` has already checked the target CPU before this function runs, so scanning it first is wasted work. The target is still reached at the end of the wrapped scan, so nothing is skipped for good.
- **Effect:** slightly cheaper task placement on every wake-up, which matters on big.LITTLE SoCs like the Exynos 1380.
- **Origin:** upstream Linux commit by Hao Jia (ByteDance), reviewed and merged by Peter Zijlstra.

### 4. `disable_cache_hot_buddy.patch`
- **File:** `kernel/sched/features.h`
- **Change:** `SCHED_FEAT(CACHE_HOT_BUDDY, true)` → `false`.
- **Why:** `CACHE_HOT_BUDDY` makes the scheduler treat "buddy" tasks as cache hot, which discourages migrating them. On SoCs with a DynamIQ Shared Unit (DSU), L2/L3 locality isn't lost when a task moves to another core inside the same cluster, so that protection isn't needed and can hurt load balancing.
- **Effect:** the scheduler migrates tasks more freely between cores, which can improve responsiveness and spread load better.
- **Origin:** Sultan Alsawaf.

---

## Memory and VFS

### 3. `clear_page_16bytes_align.patch`
- **File:** `arch/arm64/lib/clear_page.S`
- **Change:** adds `.p2align 4` before `clear_page()`.
- **Why:** with automatic zeroing of pages on allocation, a lot of CPU time is spent in `clear_page()` (it shows up in `perf top`). Since it's called in tight loops, aligning it to 16 bytes noticeably reduces the time spent in it.
- **Effect:** faster page allocation/zeroing, which means less CPU time on memory-heavy workloads.
- **Origin:** Sultan Alsawaf.

### 7. `file_struct_8bytes_align.patch`
- **File:** `include/linux/fs.h`
- **Change:** `struct file` alignment `aligned(4)` → `aligned(8)`.
- **Why:** an 8-byte alignment lets the compiler and CPU handle this very hot structure more efficiently on 64-bit ARM.
- **Effect:** the original author reports about **5% better `hackbench` results** on average.
- **Origin:** Sultan Alsawaf (adapted by Forenche).

### 10. `reduce_cache_pressure.patch`
- **File:** `fs/dcache.c`
- **Change:** `sysctl_vfs_cache_pressure` default `100` → `50`.
- **Why:** this value controls how aggressively the kernel reclaims dentry/inode caches compared to the page cache. At `50` the kernel keeps filesystem metadata cached longer.
- **Effect:** makes better use of available RAM and avoids re-reading directory/inode data from storage. It can be changed at runtime through `/proc/sys/vm/vfs_cache_pressure`; this patch only changes the default.
- **Origin:** Tyler Nijmeh.

### 9. `optimise_memcmp_noneon_a35.patch`
- **File:** `arch/arm64/lib/memcmp.S`
- **Change:** replaces the assembly implementation of `memcmp()` with a newer version from [ARM's optimized-routines](https://github.com/ARM-software/optimized-routines) (synced to revision `7a9fd1603e`).
- **How it works:** it compares 16 and 32 bytes per iteration using `ldp` and `ccmp` pairs, handles short sizes (< 16, < 8, < 4 bytes) with overlapping loads, and does **not use NEON/SIMD registers**.
- **Effect:** faster memory comparison, used constantly by the kernel (filesystems, networking, crypto and more).
- **Note:** the filename suggests it was tuned for the A35 device. It's a pure assembly rewrite, so a failure to apply usually means the kernel's `memcmp.S` differs from what the patch expects.

---

## Filesystem (F2FS)

Android devices, including this one, normally use F2FS for `/data`. These three patches tune its behavior.

### 5. `f2fs_enlarge_min_fsync_blocks.patch`
- **File:** `fs/f2fs/segment.h`
- **Change:** `DEF_MIN_FSYNC_BLOCKS` `8` → `20`.
- **Why:** raises the threshold for how many blocks must be dirty before F2FS uses the more expensive fsync path, which optimizes `fsync` performance. OPPO and Huawei production kernels use similar changes.
- **Effect:** better performance on apps that call `fsync` frequently (databases, app data writes).
- **Origin:** Jesse Chan, picked up by Adithya R.

### 6. `f2fs_reduce_congestion.patch`
- **File:** `fs/f2fs/f2fs.h`
- **Change:** `DEFAULT_IO_TIMEOUT` `20 ms` → `6 ms`.
- **Why:** on a filesystem with high utilization, congestion is hit often, and waiting a full 20 ms is expensive on critical paths such as UI rendering. 6 ms is short enough to avoid UI stalls.
- **Effect:** fewer stutters when storage is busy or nearly full.
- **Origin:** Park Ju Hyung, with Danny Lin.

### 12. `reduce_gc_thread_sleep_time.patch`
- **File:** `fs/f2fs/gc.h`
- **Change:** `DEF_GC_THREAD_URGENT_SLEEP_TIME` `500 ms` → `50 ms`.
- **Why:** Android's `vold` (IdleMaint service) normally sets this value to 50 ms, because 500 ms is too long for the garbage collector to clean invalid segments in time. On an unencrypted device `vold` can't set it, so the slow default hurts performance over time. This patch sets the right value in the kernel itself.
- **Effect:** more consistent storage performance as the device ages.
- **Origin:** Panchajanya1999, based on a Magisk change.

---

## Networking

### 8. `increase_sk_mem_packets.patch`
- **File:** `include/net/sock.h`
- **Change:** `_SK_MEM_PACKETS` `256` → `1024` (4× larger).
- **Why:** this value sets the default socket send/receive buffer sizes (`SK_WMEM_DEFAULT` / `SK_RMEM_DEFAULT`). Bigger defaults improve socket throughput.
- **Effect:** better network throughput, especially on fast connections. Memory use per socket buffer can be higher.
- **Origin:** Colin Ian King (Intel).

---

## Power management

### 2. `avoid_extra_s2idle_wake_attempts.patch`
- **File:** `drivers/base/power/wakeup.c`
- **Change:** `pm_system_wakeup()` now calls `s2idle_wake()` only when the `pm_abort_suspend` counter reaches `1`, instead of on every call.
- **Why:** one `s2idle_wake()` call is enough to wake the system from s2idle. Extra calls are redundant, and the s2idle code already handles the synchronization.
- **Effect:** fewer unnecessary wake attempts, which saves a bit of power and CPU time.
- **Origin:** Sultan Alsawaf.

### 11. `reduce_freeze_timeout.patch`
- **Files:** `kernel/power/process.c`, `kernel/power/main.c`
- **Change:**
  - `freeze_timeout_msecs` goes from `20 s` to `1 s`.
  - The sysfs write handler `pm_freeze_timeout_store()` now returns immediately, so **nothing in userspace can change** the timeout.
- **Why:** freezing processes on Android usually takes under 100 ms. If it takes longer, the remaining processes are deadlocked waiting on an already-frozen process, and spending 20 seconds trying is a waste of battery. One second is a generous limit.
- **Effect:** faster suspend failure recovery and less power wasted in stuck suspends.
- **Origin:** Sultan Alsawaf.

---

## CPU frequency

### 13. `scaling_min_freq_limit_a35x.patch`
- **File:** `drivers/cpufreq/cpufreq.c`
- **Change:** adds a new read/write sysfs attribute, **`scaling_min_freq_limit`**, to each cpufreq policy:
  - The value is stored per CPU group (policy `related_cpus`), with room for up to 3 groups.
  - When a policy is set, the minimum frequency is clamped with `min(requested_min, limit)`.
  - The default is `INT_MAX`, so **it does nothing until something writes a value**.
- **Why:** it lets userspace (for example a KernelSU battery module) cap how high the *minimum* frequency can be forced, even when the system or vendor code requests a higher floor. Without it, boost requests can keep the CPU at high frequencies.
- **Effect:** a new tuning knob at `/sys/devices/system/cpu/cpufreq/policy*/scaling_min_freq_limit`. On its own the patch has no effect on behavior; it enables modules like [GutsBatteryTuning](https://github.com/Zaahen7/GutsBatteryTuning) to take advantage of it.
- **Note:** this is a custom patch and has no upstream commit header.

---

## Log noise reduction

Excess kernel logging wastes CPU cycles and fills the log buffer with messages nobody needs.

### 14. `silence_irq_cpu_logspam.patch`
- **File:** `kernel/irq/cpuhotplug.c`
- **Change:** `pr_warn_ratelimited()` → `pr_debug_ratelimited()` for the *"IRQ%u: set affinity failed"* message.
- **Why:** when CPUs go offline and IRQs are moved away, this warning is printed often and doesn't point to a real problem.
- **Effect:** a cleaner `dmesg`. The message only appears if debug logging is enabled.
- **Origin:** Jebaitedneko, Cyber Knight.

### 15. `silence_system_logspam.patch`
- **File:** `kernel/printk/printk.c`
- **Change:** in `devkmsg_write()`, any message containing `healthd`, `logd` or `dashd` is dropped before reaching the kernel log.
- **Why:** while charging, `healthd` and `dashd` write a message every few seconds, and `logd` logs when an app launches. They are noisy and not useful.
- **Effect:** a quieter kernel log (`/dev/kmsg`). Those messages are lost, so if you debug those daemons, disable this patch.
- **Origin:** atndko, Wahid Khan, Vaisakh Murali, Cyber Knight.

---

## Adding or removing patches

- **Add:** drop a new `.patch` file in this folder, in `patch -p1` format (relative to the kernel root). It will run automatically, in alphabetical order.
- **Remove:** delete the file, or turn off *Apply kernel optimization patches* in the workflow to skip all of them.
