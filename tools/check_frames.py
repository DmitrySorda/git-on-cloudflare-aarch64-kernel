#!/usr/bin/env python3
"""Проверка кадра стека в исходниках AArch64-ядра (src/*.S).

Кадр функции обязан вернуться к исходному SP: иначе вызывающий — а в драйвере
это C-код — получает сдвинутый SP и портит свой кадр. Харнессы на ассемблере
такую ошибку не видят: значения результата не меняются, портится только стек
вызывающего (в C это «stack smashing detected» или падение на ret).

Что проверяется по каждому .S:
  * выделение кадра: stp/str X, [sp, #-N]!, sub sp, sp, #N;
  * освобождение: ldp/ldr [sp], #N, add sp, sp, #N, mov sp, x29;
  * кадр не снят: сумма освобождений меньше суммы выделений;
  * обращение за кадром: [sp, #K] с K >= размера своего кадра;
  * «общий хвост» (b на метку другого символа, как inflate_lim -> inflate_body)
    не проверяется: кадр делится между функциями.

Разбор приблизительный (линейный, без потока управления), поэтому функции с
несколькими выходами проверяются по сумме: у них освобождений столько же,
сколько выходов. Отчёт — по одной строке на находку.

Запуск: python3 tools/check_frames.py [каталог]
Код возврата: 0 — чисто, 1 — есть находки.
"""
import os
import re
import sys

ALLOC_PRE = re.compile(r'\b(?:stp|str|stur)\b[^\n]*\[\s*sp\s*,\s*#\s*-(\d+)\s*\]\s*!')
FREE_POST = re.compile(r'\b(?:ldp|ldr|ldur)\b[^\n]*\[\s*sp\s*\]\s*,\s*#\s*(\d+)')
SUB_SP = re.compile(r'^\s*sub\s+sp\s*,\s*sp\s*,\s*#\s*(\d+)')
ADD_SP = re.compile(r'^\s*add\s+sp\s*,\s*sp\s*,\s*#\s*(\d+)')
MOV_SP = re.compile(r'^\s*mov\s+sp\s*,\s*x?29\b')
FUNC = re.compile(r'^([A-Za-z_][A-Za-z0-9_.]*):\s*(?://.*)?$')
TAIL_B = re.compile(r'^\s*b\s+([A-Za-z_][A-Za-z0-9_]*)\s*$')
SP_OFF = re.compile(r'\[\s*sp\s*,\s*#\s*(\d+)\s*\]')
SP_DYN = re.compile(r'!|\[\s*sp\s*\]\s*,\s*#')


def strip_comment(line):
    idx = line.find('//')
    if idx >= 0:
        line = line[:idx]
    if line.lstrip().startswith('#'):
        line = ''
    return line


def analyse(path):
    funcs = []
    cur = None
    with open(path, encoding='utf-8', errors='replace') as fh:
        for lineno, raw in enumerate(fh, 1):
            line = strip_comment(raw).rstrip()
            if not line:
                continue
            m = FUNC.match(line)
            if m and not line.lstrip().startswith('.L'):
                name = m.group(1)
                if name.endswith('_end'):
                    continue
                cur = {'name': name, 'line': lineno, 'alloc': 0, 'free': 0,
                       'tails': [], 'offs': [], 'has_ret': False}
                funcs.append(cur)
                continue
            if cur is None:
                continue
            if line.strip() == 'ret':
                cur['has_ret'] = True
            s = SUB_SP.search(line)
            a = ADD_SP.search(line)
            if s:
                cur['alloc'] += int(s.group(1))
            elif a:
                cur['free'] += int(a.group(1))
            elif MOV_SP.search(line):
                cur['free'] = cur['alloc']
            else:
                p = ALLOC_PRE.search(line)
                if p:
                    cur['alloc'] += int(p.group(1))
                f = FREE_POST.search(line)
                if f:
                    cur['free'] += int(f.group(1))
                t = TAIL_B.match(line)
                if t:
                    cur['tails'].append(t.group(1))
                if not SP_DYN.search(line) and not ALLOC_PRE.search(line):
                    o = SP_OFF.search(line)
                    if o:
                        cur['offs'].append((lineno, int(o.group(1))))
    return funcs


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else 'src'
    bad = 0
    total = 0
    skipped = 0
    for name in sorted(os.listdir(root)):
        if not name.endswith('.S'):
            continue
        path = os.path.join(root, name)
        funcs = analyse(path)
        targets = set()
        for fn in funcs:
            targets.update(fn['tails'])
        shared = set(targets)
        for i, fn in enumerate(funcs):
            if fn['tails']:
                shared.add(fn['name'])
            # Функция без ret проваливается в следующую (inflate -> inflate_body):
            # кадр выделен здесь, снимается там — обе не проверяются.
            if not fn['has_ret']:
                shared.add(fn['name'])
                if i + 1 < len(funcs):
                    shared.add(funcs[i + 1]['name'])
        for fn in funcs:
            total += 1
            if fn['name'] in shared:
                skipped += 1
                continue
            if fn['free'] < fn['alloc']:
                bad += 1
                print('%s:%d: %s: выделено %d, освобождено %d (кадр не снят)'
                      % (path, fn['line'], fn['name'], fn['alloc'],
                         fn['free']))
                continue
            for lineno, off in fn['offs']:
                if off >= fn['alloc']:
                    bad += 1
                    print('%s:%d: %s: обращение к [sp, #%d] за кадром (%d байт)'
                          % (path, lineno, fn['name'], off, fn['alloc']))
                    break
    if bad:
        print('check-frames: FAIL — находок: %d из %d функций' % (bad, total))
        return 1
    print('check-frames: PASS — кадры сбалансированы (%d функций, '
          'общий хвост у %d)' % (total, skipped))
    return 0


if __name__ == '__main__':
    sys.exit(main())
