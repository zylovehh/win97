//
//  UniversalShim.h
//  win97
//
//  通用档沙箱逃逸垫层（GPL-3.0 上游实现，原样引入）。
//

/*
     通用档沙箱逃逸（iOS 15.0 - 27.3 RC）。
     基于 GPL-3.0 开源实现引入，遵循 GNU General Public License v3。

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#ifndef UniversalShim_h
#define UniversalShim_h

#import <Foundation/Foundation.h>

void hd_set_logger(void (^log)(NSString *line));

NSDictionary *hd_connect(void);
void hd_reset_connection(void);                 // 本仓新增：超时后丢弃连接以便重试
NSDictionary *hd_grant(NSString *path);         // the bug: resolve a caller bookmark -> scope

NSDictionary *hd_signing_info(void);            // 本仓新增：读本进程实际签名权限（照参考实现的写法）

NSDictionary *hd_status(NSString *path);
NSDictionary *hd_list(NSString *path);
NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes);

NSDictionary *hd_identity(void);

NSDictionary *hd_fid_grant(NSString *path);     // LocalStorage route, fid=<inode>
NSDictionary *hd_photos_grant(NSString *path);  // PhotosFileProvider route, relative traversal

// 本仓新增：令牌导出/导入（令牌助手 ↔ 壁纸匣互通）。
// export_token 只解析拿令牌、不消费；import_token 把外部令牌吃进本进程并验读写。
NSDictionary *hd_export_token(NSString *path);
NSDictionary *hd_import_token(NSString *path, NSString *token);
// 本仓新增：分路导出。route 取 @"direct"（直路）/ @"fid"（索引路）/ @"photos"（照片路），
// 只跑指定的一条路，令牌格式与 hd_export_token 完全一致。
NSDictionary *hd_export_token_route(NSString *path, NSString *route);
// box 式三根直领（hotg0g）：载体 fid 重写直接领容器/媒体/资料库并消费验读写。
NSDictionary *hd_box_roots(void);

// 本仓新增：令牌自签发。访问权已在手时，用系统接口 sandbox_extension_issue_file
// 给目标路径现造一张可转交的读写令牌（不绑包名），消费验读写通过才返回。
NSDictionary *hd_issue_token(NSString *path);

// 本仓新增：落盘日志。返回最近 maxLines 行（旧→新），读不到返回空数组。
// 闪退后重开 App，界面用它把「上次运行」的日志显示出来。
NSArray<NSString *> *hd_read_log_file(NSUInteger maxLines);

// 本仓新增：载体书签纯导出。返回垫层造好的 FileProvider 载体书签的 base64
// 字符串（调用方 free），不解析、不消费、不碰 daemon。拿不到返回 NULL。
// 令牌助手用它把书签写到「文件」App 可见的共享位置，供探测工具自动采用。
const char * _Nullable hd_export_carrier_b64(void);

// 本仓新增：从文件导入真载体（如参考探测导出的载体文件）。字节原样吃进、
// 解析 0x2070 装为最高优先载体并落盘；结构不合法返回 ok=NO。
NSDictionary *hd_import_carrier(NSData *data);

// 本仓新增：自签载体（照参考探测 adoptSelfCarrier 原样走法）。给自己的沙盒
// 主目录造书签（options 0），解析 0x2070 装为最高优先载体并落盘，成功返回
// ok=YES。选择器发的书签没有 0x2070，真机实证不可用，入口只有这个自签路。
NSDictionary *hd_adopt_self_carrier(void);

#endif /* UniversalShim_h */
