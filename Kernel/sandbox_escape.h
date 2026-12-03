#ifndef sandbox_escape_h
#define sandbox_escape_h

#include <stdint.h>

int sandbox_access_is_active(void);
int sandbox_escape(uint64_t self_proc);
int sandbox_elevate_to_root(uint64_t self_proc);

/// 逃逸过程逐步日志钩子：每完成一步调一次（纯 C 函数指针，Swift 侧桥到
/// 界面日志）。真机见过逃逸把进程直接带崩——有逐步日志才能定位崩在哪步。
void sandbox_set_log_fn(void (*fn)(const char *msg));

#endif
