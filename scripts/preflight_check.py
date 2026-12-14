#!/usr/bin/env python3
"""发版前自检：在编译前把能静态查出来的问题先查出来，别等真机重试。

检查项（发现即报错，退出码 1）：
1. project.pbxproj 可解析：大括号配平、PBXBuildFile 引用的 fileRef 都有定义。
2. 内存管理一致性：参与编译的 .m 若按 MRC 编译（条目无 -fobjc-arc 且工程未开
   CLANG_ENABLE_OBJC_ARC），源码里必须真有手工内存管理调用；上游 ARC 风格代码
   被 MRC 编译会出悬垂对象（2026-12-13 通用档闪退根因）。
3. codemagic.yaml 里的 TAG 是 Vx.y.z 格式。
"""
import re
import sys

PBXPROJ = "Win97.xcodeproj/project.pbxproj"
YAML = "codemagic.yaml"

errors = []

# 已知有意按 MRC 跑的老文件（内核利用/隧道代码，一直如此且已验证可用）。
# 新文件要么开 ARC，要么确属手工内存管理；加进这个名单要慎重。
KNOWN_MRC = {
    "DirectWrite.m",
    "DirectWriteShim.m",
    "krw.m",
    "kutils.m",
    "offsets.m",
    "vnode.m",
}


def check_pbxproj(text):
    if text.count("{") != text.count("}"):
        errors.append("pbxproj 大括号不配平")
        return

    # PBXBuildFile 条目：id -> (fileRef, 其余字段)
    build_files = {}
    for m in re.finditer(
        r"^\t\t(\S+) /\* .*? \*/ = \{isa = PBXBuildFile; fileRef = (\S+) /(?!;)(.*?)\;(.*?)\};$",
        text, re.M,
    ):
        build_files[m.group(1)] = (m.group(2), m.group(4))

    # 全部对象 id（fileRef 可指向文件、变体组等；本工程变体组混在 PBXGroup 区段里）
    object_ids = set(re.findall(r"^\t\t(\S+) /\* .*? \*/ = \{isa = ", text, re.M))
    for bid, (fref, _rest) in build_files.items():
        if fref not in object_ids:
            errors.append(f"PBXBuildFile {bid} 引用了未定义的 fileRef {fref}")

    # fileRef -> 磁盘路径（pbxproj 里的 path 只含文件名，实际按仓库内查找）
    all_files = {p.name: p for p in __import__("pathlib").Path(".").rglob("*.m") if ".git" not in p.parts}

    project_arc = "CLANG_ENABLE_OBJC_ARC = YES" in text

    sources_section = re.search(
        r"/\* Begin PBXSourcesBuildPhase section \*/(.*?)/\* End PBXSourcesBuildPhase section \*/",
        text, re.S,
    )
    if not sources_section:
        errors.append("找不到 PBXSourcesBuildPhase 区段")
        return

    name_by_id = dict(re.findall(r"^\t\t(\S+) /\* (.*?) \*/ = \{isa = PBXBuildFile", text, re.M))
    for bid in re.findall(r"(\S+) /\* .*? \*/", sources_section.group(1)):
        if bid not in build_files:
            continue
        fref, rest = build_files[bid]
        src_name = name_by_id.get(bid, "").removesuffix(" in Sources")
        if not src_name.endswith(".m"):
            continue
        if project_arc or "-fobjc-arc" in rest or src_name in KNOWN_MRC:
            continue
        path = all_files.get(src_name)
        if path is None:
            errors.append(f"{src_name} 按 MRC 编译，但仓库里找不到同名源文件")
            continue
        try:
            src = path.read_text(encoding="utf-8")
        except OSError:
            errors.append(f"{src_name} 按 MRC 编译，但源文件 {path} 读不到")
            continue
        manual = len(re.findall(r"\[[^\]]+ (?:retain|release|autorelease)\]|@autoreleasepool|__bridge", src))
        if manual == 0:
            errors.append(f"{src_name} 按 MRC 编译但源码是 ARC 风格（无任何手工内存管理）——会悬垂崩溃，需加 -fobjc-arc")


def check_tag(text):
    if not re.search(r'TAG="(V\d+\.\d+\.\d+)"', text):
        errors.append("codemagic.yaml 里找不到 Vx.y.z 格式的 TAG")


def main():
    try:
        pbx = open(PBXPROJ, encoding="utf-8").read()
    except OSError as e:
        print(f"读不了 {PBXPROJ}: {e}")
        return 1
    check_pbxproj(pbx)

    try:
        check_tag(open(YAML, encoding="utf-8").read())
    except OSError as e:
        print(f"读不了 {YAML}: {e}")
        return 1

    if errors:
        print("自检未过：")
        for e in errors:
            print(f"  - {e}")
        return 1
    print("自检通过：pbxproj 结构完整，.m 编译内存管理设置一致，TAG 格式正确。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
