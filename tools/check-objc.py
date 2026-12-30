#!/usr/bin/env python3
"""Verify every @objc_class, @objc, and @objc_super declaration in *.blood against macOS runtime."""
import ctypes
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SKIP_DIRS = {".blood", "build", "tmp", ".git", ".claude"}
FRAMEWORKS = [
    "Foundation",
    "AppKit",
    "Metal",
    "AVFoundation",
    "QuartzCore",
    "UniformTypeIdentifiers",
    "CoreText",
    "ImageIO",
]

for fw in FRAMEWORKS:
    ctypes.CDLL(f"/System/Library/Frameworks/{fw}.framework/{fw}")

objc = ctypes.CDLL("/usr/lib/libobjc.A.dylib")
objc.objc_getClass.restype = ctypes.c_void_p
objc.objc_getClass.argtypes = [ctypes.c_char_p]
objc.objc_getMetaClass.restype = ctypes.c_void_p
objc.objc_getMetaClass.argtypes = [ctypes.c_char_p]
objc.class_getName.restype = ctypes.c_char_p
objc.class_getName.argtypes = [ctypes.c_void_p]
objc.sel_registerName.restype = ctypes.c_void_p
objc.sel_registerName.argtypes = [ctypes.c_char_p]
objc.sel_getName.restype = ctypes.c_char_p
objc.sel_getName.argtypes = [ctypes.c_void_p]
objc.class_respondsToSelector.restype = ctypes.c_bool
objc.class_respondsToSelector.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
objc.objc_copyClassList.restype = ctypes.POINTER(ctypes.c_void_p)
objc.objc_copyClassList.argtypes = [ctypes.POINTER(ctypes.c_uint)]
objc.class_copyMethodList.restype = ctypes.POINTER(ctypes.c_void_p)
objc.class_copyMethodList.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint)]
objc.method_getName.restype = ctypes.c_void_p
objc.method_getName.argtypes = [ctypes.c_void_p]
objc.objc_copyProtocolList.restype = ctypes.POINTER(ctypes.c_void_p)
objc.objc_copyProtocolList.argtypes = [ctypes.POINTER(ctypes.c_uint)]


class ObjcMethodDescription(ctypes.Structure):
    _fields_ = [("name", ctypes.c_void_p), ("types", ctypes.c_char_p)]


objc.protocol_copyMethodDescriptionList.restype = ctypes.POINTER(ObjcMethodDescription)
objc.protocol_copyMethodDescriptionList.argtypes = [
    ctypes.c_void_p, ctypes.c_bool, ctypes.c_bool, ctypes.POINTER(ctypes.c_uint)
]
libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
libc.free.argtypes = [ctypes.c_void_p]


def collect_runtime_selectors() -> set[str]:
    sels: set[str] = set()
    n = ctypes.c_uint(0)
    classes = objc.objc_copyClassList(ctypes.byref(n))
    for i in range(n.value):
        cls = classes[i]
        for target in (cls, objc.objc_getMetaClass(objc.class_getName(cls))):
            if not target:
                continue
            mcount = ctypes.c_uint(0)
            methods = objc.class_copyMethodList(target, ctypes.byref(mcount))
            for j in range(mcount.value):
                s = objc.sel_getName(objc.method_getName(methods[j]))
                if s:
                    sels.add(s.decode("utf-8", "ignore"))
            if methods:
                libc.free(methods)
    if classes:
        libc.free(classes)

    pn = ctypes.c_uint(0)
    protos = objc.objc_copyProtocolList(ctypes.byref(pn))
    for i in range(pn.value):
        p = protos[i]
        for req in (True, False):
            for inst in (True, False):
                mc = ctypes.c_uint(0)
                descs = objc.protocol_copyMethodDescriptionList(p, req, inst, ctypes.byref(mc))
                for j in range(mc.value):
                    if descs[j].name:
                        s = objc.sel_getName(descs[j].name)
                        if s:
                            sels.add(s.decode("utf-8", "ignore"))
                if descs:
                    libc.free(descs)
    if protos:
        libc.free(protos)
    return sels


def count_params(param_list: str) -> int:
    s = param_list.strip().rstrip(",").strip()
    if not s:
        return 0
    depth = 0
    count = 1
    for ch in s:
        if ch in "([{<":
            depth += 1
        elif ch in ")]}>":
            depth -= 1
        elif ch == "," and depth == 0:
            count += 1
    return count


def class_has_selector(cls_name: str, sel_name: str) -> bool:
    sel = objc.sel_registerName(sel_name.encode())
    cls = objc.objc_getClass(cls_name.encode())
    meta = objc.objc_getMetaClass(cls_name.encode())
    return bool(
        (cls and objc.class_respondsToSelector(cls, sel))
        or (meta and objc.class_respondsToSelector(meta, sel))
    )


# Unambiguous AppKit/Foundation receiver parameter names -> ObjC class.
RECEIVER_CLASSES = {
    "window": "NSWindow",
    "app": "NSApplication",
    "defaults": "NSUserDefaults",
    "screen": "NSScreen",
    "cursor": "NSCursor",
    "pb": "NSPasteboard",
    "ws": "NSWorkspace",
    "menu": "NSMenu",
}


def main() -> int:
    files = [
        p for p in sorted(ROOT.rglob("*.blood"))
        if not any(part in SKIP_DIRS for part in p.relative_to(ROOT).parts)
    ]

    # Collect selectors dynamically registered via class_addMethod/add_method in Blood code.
    custom_sels: set[str] = set()
    add_re = re.compile(r'sel_static\(std\.ffi\.cstr_static\("([^"]+)"\)\)')
    for path in files:
        text = path.read_text()
        if "add_method" in text or "class_addMethod" in text:
            for m in add_re.finditer(text):
                custom_sels.add(m.group(1))

    runtime_sels = collect_runtime_selectors()
    errors: list[str] = []

    attr_re = re.compile(r'^\s*@(objc_class|objc|objc_super)\("([^"]+)"\)\s*$')
    fn_start_re = re.compile(r'^\s*(?:pub\s+|priv\s+)?fn\s+(\w+)\s*\(')

    for path in files:
        rel = path.relative_to(ROOT)
        lines = path.read_text().splitlines()
        i = 0
        while i < len(lines):
            m = attr_re.match(lines[i])
            if not m:
                i += 1
                continue
            kind, name = m.group(1), m.group(2)
            j = i + 1
            while j < len(lines) and not lines[j].strip():
                j += 1
            fm = fn_start_re.match(lines[j]) if j < len(lines) else None
            if not fm:
                errors.append(f"{rel}:{i + 1}: @{kind}(\"{name}\") has no following fn")
                i += 1
                continue
            fn_name = fm.group(1)
            # Gather parameter list across lines up to the matching ')'.
            chunk = lines[j][fm.end():]
            depth = 1
            pos = 0
            while depth > 0:
                while pos < len(chunk) and depth > 0:
                    if chunk[pos] == "(":
                        depth += 1
                    elif chunk[pos] == ")":
                        depth -= 1
                    pos += 1
                if depth > 0:
                    j += 1
                    if j >= len(lines):
                        break
                    chunk += " " + lines[j]
            params = chunk[:pos - 1]
            nparams = count_params(params)

            if kind == "objc_class":
                if not objc.objc_getClass(name.encode()):
                    errors.append(f"{rel}:{i + 1}: @objc_class(\"{name}\") not found in macOS runtime")
            else:
                expected = name.count(":") + (2 if kind == "objc_super" else 1)
                if nparams != expected:
                    errors.append(
                        f"{rel}:{i + 1}: @{kind}(\"{name}\") on {fn_name} expects {expected} params, got {nparams}"
                    )
                if name not in runtime_sels and name not in custom_sels:
                    errors.append(f"{rel}:{i + 1}: @{kind}(\"{name}\") selector not found in macOS runtime")
                elif kind == "objc":
                    first_param = params.split(",")[0].strip() if params.strip() else ""
                    pname = first_param.split(":")[0].strip().split()[-1] if ":" in first_param else ""
                    target_cls = RECEIVER_CLASSES.get(pname)
                    if target_cls and name not in custom_sels and not class_has_selector(target_cls, name):
                        errors.append(
                            f"{rel}:{i + 1}: {target_cls} does not respond to @{kind}(\"{name}\") ({fn_name})"
                        )
            i = j + 1

    if errors:
        for e in errors:
            print(e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
