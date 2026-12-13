// История коммитов: поля заголовка (родители, время коммитера), таблица
// «уже видели» и очередь обхода в том порядке, что даёт «git rev-list».
//
// Порт x86-64 ядра (src/history.asm основного проекта), символы 1:1,
// контракты те же, регистры другие. Слой работает только с буферами
// вызывающего: системных вызовов и файлов здесь нет, состояния в .bss нет.
//
//   commit_next_parent: x0 = тело коммита, x1 = длина, x2 = курсор (0 в первый
//               раз). x0 = указатель на 40 hex родителя, x1 = курсор
//               следующего вызова (при x0 = 0 — длина тела); x0 = 0 —
//               родителей не осталось. Разбор идёт до первой пустой строки
//               (ложный "parent <sha>" из сообщения родителем не считается).
//               Родители возвращаются в порядке строк файла коммита.
//   commit_committer_time: x0 = тело коммита, x1 = длина. x0 = время
//               коммитера в секундах Unix из строки «committer Name <email>
//               <секунды> <смещение>»; -1 — строки нет или секунды не
//               десятичные. Секунды — цифры, за которыми конец строки или
//               пробел; несколько пробелов после '>' и перед секундами
//               допускаются; знак у секунд и переполнение int64 — отказ.
//               Строки сообщения (после первой пустой) не разбираются.
//   ident_time: x0 = запрос {0: тело коммита или тега, 8: длина,
//               16: ключевое слово («committer», «author», «tagger»), 24: его
//               длина, 32: адрес результата}. Результат — три поля по 8 байт:
//               {0: секунды Unix (int64), 8: смещение пояса в секундах со
//               знаком (+0300 -> +10800, -0530 -> -19800), 16: 1 — в строке
//               было смещение, 0 — нет}. x0 = 1 — строка найдена и
//               разобрана; 0 — строки нет или она не разбирается (результат
//               тогда обнулён). Пояс: цифры делятся на 100 (часы) и по
//               модулю 100 (минуты), смещение = часы*3600 + минуты*60 —
//               дословно правило git. Байты после цифр пояса не разбираются.
//   ident_calendar: x0 = запрос {0: секунды (int64, неотрицательные),
//               8: пояс в секундах (int64, со знаком), 16: 1 — пояс был,
//               24: буфер, 32: вместимость (нужна не меньше 64), 40: вид:
//                 0 — «Www Mmm D HH:MM:SS YYYY +hhmm»;
//                 1 — «YYYY-MM-DD»; 2 — только пояс, «+hhmm»}.
//               x0 = длина текста без NUL (NUL пишется); -1 — вместимости
//               меньше 64; -2 — дату не представить (локальное время раньше
//               эпохи). Правила git: локальное время = секунды + пояс,
//               календарь — по UTC от локального времени (Hinnant), день
//               недели: 1970-01-01 — четверг, день месяца без заполнения
//               нулём, пояс — «%+05d» от числа hhmm, у нуля знак «+».
//   hist_seen:  x0 = запрос {0: таблица, 8: число бит n (ёмкость 2^n
//               записей), 16: 20 байт SHA}. Запись таблицы — 24 байта: 20
//               байт SHA и dword-признак занятости. x0 = 1 — уже был;
//               0 — вставлен; -1 — таблица полна (и при нулевом запросе).
//               Номер гнезда — первые 8 байт SHA как big-endian, младшие n
//               бит; коллизии — линейное пробирование.
//   hist_pq_push: x0 = запрос {0: очередь, 8: время, 16: 20 байт SHA}.
//               Очередь — {0: вместимость (число записей), 8: число занятых},
//               далее записи по 28 байт (время — 8, SHA — 20). x0 = 1 —
//               добавлено; 0 — очередь полна; -1 — нулевой запрос.
//               Порядок — как у git rev-list: новый элемент встаёт после
//               всех равных по дате (вставка по дате, знаковое сравнение).
//   hist_pq_pop: x0 = запрос {0: очередь, 8: буфер времени (8 байт),
//               16: буфер SHA (20 байт)}. x0 = 1 — достали; 0 — пусто.
//
// Регистры: листовые функции меняют только x0-x18; идентичность (ident_time,
// ident_calendar) открывает кадр и держит состояние в x19-x28. Стек
// выровнен на 16. Байты за пределами переданных буферов не читаются.

    .text
    .align 4

// Следующий родитель коммита: x0 = 40 hex или 0, x1 = курсор.
    .global commit_next_parent
    .global commit_next_parent_end

commit_next_parent:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0                  // тело коммита
    mov     x20, x1                  // длина
    mov     x21, x2                  // курсор
.Lcnp_loop:
    mov     x0, x19
    mov     x1, x20
    mov     x2, x21
    bl      commit_next_sha
    mov     x21, x2                  // курсор следующей строки
    cbz     x0, .Lcnp_none           // заголовки коммита кончились
    cmp     w1, #2
    b.ne    .Lcnp_loop               // "tree " — не родитель
    mov     x1, x21
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
.Lcnp_none:
    mov     x0, #0
    mov     x1, x20                  // курсор за концом тела
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
commit_next_parent_end:

// Время коммитера: x0 = секунды Unix или -1.
    .global commit_committer_time
    .global commit_committer_time_end

commit_committer_time:
    mov     x9, x0                   // тело коммита
    mov     x10, x1                  // конец тела
    add     x10, x10, x0
    mov     x11, x0                  // начало текущей строки
.Lcct_line:
    cmp     x11, x10
    b.hs    .Lcct_none               // строк не осталось
    mov     x12, x11
.Lcct_eol:
    cmp     x12, x10
    b.hs    .Lcct_eol_end
    ldrb    w13, [x12]
    cmp     w13, #10
    b.eq    .Lcct_eol_end
    add     x12, x12, #1
    b       .Lcct_eol
.Lcct_eol_end:
    cmp     x12, x11
    b.eq    .Lcct_none               // пустая строка — заголовки кончились
    sub     x13, x12, x11            // длина строки
    cmp     x13, #11                 // короче «committer » нет
    b.lo    .Lcct_next
    // «committer » — 10 байт в начале строки
    ldrb    w14, [x11]
    cmp     w14, #0x63               // 'c'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #1]
    cmp     w14, #0x6F               // 'o'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #2]
    cmp     w14, #0x6D               // 'm'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #3]
    cmp     w14, #0x6D               // 'm'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #4]
    cmp     w14, #0x69               // 'i'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #5]
    cmp     w14, #0x74               // 't'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #6]
    cmp     w14, #0x74               // 't'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #7]
    cmp     w14, #0x65               // 'e'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #8]
    cmp     w14, #0x72               // 'r'
    b.ne    .Lcct_next
    ldrb    w14, [x11, #9]
    cmp     w14, #0x20               // ' '
    b.ne    .Lcct_next
    add     x14, x11, #10            // поле имени
.Lcct_gt:
    cmp     x14, x12
    b.hs    .Lcct_bad                // '>' нет — строку не разобрать
    ldrb    w15, [x14]
    cmp     w15, #0x3E               // '>'
    b.eq    .Lcct_gt_found
    add     x14, x14, #1
    b       .Lcct_gt
.Lcct_gt_found:
    add     x14, x14, #1
.Lcct_space:
    cmp     x14, x12
    b.hs    .Lcct_bad                // за '>' пусто
    ldrb    w15, [x14]
    cmp     w15, #0x20
    b.ne    .Lcct_digits
    add     x14, x14, #1
    b       .Lcct_space
.Lcct_digits:
    mov     x15, #0                  // секунды
    mov     x16, #0                  // число цифр
.Lcct_digit:
    cmp     x14, x12
    b.hs    .Lcct_after             // строка кончилась на цифрах
    ldrb    w17, [x14]
    sub     w17, w17, #0x30
    cmp     w17, #9
    b.hi    .Lcct_after             // не цифра
    // переполнение int64: x15*10 + цифра > INT64_MAX — отказ
    movz    x1, #0xCCCC
    movk    x1, #0xCCCC, lsl #16
    movk    x1, #0xCCCC, lsl #32
    movk    x1, #0x0CCC, lsl #48     // 922337203685477580
    cmp     x15, x1
    b.hi    .Lcct_bad
    b.ne    .Lcct_mul
    cmp     w17, #7                  // *10 + 8/9 уже не влезает
    b.hi    .Lcct_bad
.Lcct_mul:
    mov     x1, #10
    madd    x15, x15, x1, x17
    add     x16, x16, #1
    add     x14, x14, #1
    b       .Lcct_digit
.Lcct_after:
    cbz     x16, .Lcct_bad           // цифр нет — секунды не десятичные
    cmp     x14, x12
    b.hs    .Lcct_done               // строка кончилась ровно на цифрах
    ldrb    w17, [x14]
    cmp     w17, #0x20
    b.ne    .Lcct_bad                // за секундами не смещение
.Lcct_done:
    mov     x0, x15
    ret
.Lcct_bad:
    mov     x0, #-1
    ret
.Lcct_none:
    mov     x0, #-1
    ret
.Lcct_next:
    mov     x11, x12
    cmp     x11, x10
    b.hs    .Lcct_none               // последняя строка без '\n'
    add     x11, x11, #1             // через '\n'
    b       .Lcct_line
commit_committer_time_end:

// Секунды и пояс из строки идентичности: x0 = 1 / 0, три поля в результате.
// Ключевое слово сверяется в начале строки, за ним ровно один пробел; строки
// разбираются до первой пустой, как и в commit_committer_time.
    .global ident_time
    .global ident_time_end

ident_time:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    ldr     x19, [x0]                // тело коммита или тега
    ldr     x20, [x0, #8]            // длина
    ldr     x21, [x0, #16]           // ключевое слово
    ldr     x22, [x0, #24]           // его длина
    ldr     x23, [x0, #32]           // адрес результата
    add     x10, x19, x20            // конец тела
    mov     x11, x19                 // начало текущей строки
.Lit_line:
    cmp     x11, x10
    b.hs    .Lit_zero                // строк не осталось
    mov     x9, x11
.Lit_eol:
    cmp     x9, x10
    b.hs    .Lit_eol_end
    ldrb    w12, [x9]
    cmp     w12, #10
    b.eq    .Lit_eol_end
    add     x9, x9, #1
    b       .Lit_eol
.Lit_eol_end:
    cmp     x9, x11
    b.eq    .Lit_zero                // пустая строка — заголовки кончились
    sub     x13, x9, x11             // длина строки
    cmp     x13, x22
    b.ls    .Lit_next                // короче «слово + пробел»
    mov     x14, #0
.Lit_kw:
    cmp     x14, x22
    b.hs    .Lit_kw_end
    ldrb    w15, [x11, x14]
    ldrb    w16, [x21, x14]
    cmp     w15, w16
    b.ne    .Lit_next                // строка начинается с другого слова
    add     x14, x14, #1
    b       .Lit_kw
.Lit_kw_end:
    ldrb    w15, [x11, x22]
    cmp     w15, #0x20
    b.ne    .Lit_next                // за словом не пробел
    add     x14, x11, x22
    add     x14, x14, #1             // поле имени
.Lit_gt:
    cmp     x14, x9
    b.hs    .Lit_bad                 // '>' нет — строку не разобрать
    ldrb    w15, [x14]
    cmp     w15, #0x3E
    b.eq    .Lit_gt_found
    add     x14, x14, #1
    b       .Lit_gt
.Lit_gt_found:
    add     x14, x14, #1
.Lit_space:
    cmp     x14, x9
    b.hs    .Lit_bad                 // за '>' пусто
    ldrb    w15, [x14]
    cmp     w15, #0x20
    b.ne    .Lit_digits
    add     x14, x14, #1
    b       .Lit_space
.Lit_digits:
    mov     x15, #0                  // секунды
    mov     x16, #0                  // число цифр
.Lit_digit:
    cmp     x14, x9
    b.hs    .Lit_after
    ldrb    w17, [x14]
    sub     w17, w17, #0x30
    cmp     w17, #9
    b.hi    .Lit_after
    movz    x1, #0xCCCC              // переполнение int64: см. commit_committer_time
    movk    x1, #0xCCCC, lsl #16
    movk    x1, #0xCCCC, lsl #32
    movk    x1, #0x0CCC, lsl #48
    cmp     x15, x1
    b.hi    .Lit_bad
    b.ne    .Lit_mul
    cmp     w17, #7
    b.hi    .Lit_bad
.Lit_mul:
    mov     x1, #10
    madd    x15, x15, x1, x17
    add     x16, x16, #1
    add     x14, x14, #1
    b       .Lit_digit
.Lit_after:
    cbz     x16, .Lit_bad            // цифр нет — секунды не десятичные
    str     x15, [x23]               // секунды
    str     xzr, [x23, #8]           // пояса пока нет
    str     xzr, [x23, #16]
    cmp     x14, x9
    b.hs    .Lit_ok                  // строка кончилась ровно на секундах
.Lit_gap:
    ldrb    w15, [x14]
    cmp     w15, #0x20
    b.ne    .Lit_sign
    add     x14, x14, #1
    cmp     x14, x9
    b.lo    .Lit_gap
    b       .Lit_ok                  // только пробелы до конца — пояса нет
.Lit_sign:
    ldrb    w15, [x14]
    cmp     w15, #0x2B               // '+'
    b.eq    .Lit_plus
    cmp     w15, #0x2D               // '-'
    b.ne    .Lit_bad                 // за секундами не знак пояса
    mov     x24, #1
    b       .Lit_tz
.Lit_plus:
    mov     x24, #0
.Lit_tz:
    add     x14, x14, #1             // первая цифра пояса
    mov     x15, #0                  // число пояса без знака
    mov     x16, #0                  // его цифр
.Lit_tz_digit:
    cmp     x14, x9
    b.hs    .Lit_tz_done
    ldrb    w17, [x14]
    sub     w17, w17, #0x30
    cmp     w17, #9
    b.hi    .Lit_tz_done             // за цифрами пояса разбор кончился: как git
    movz    x1, #0xCCCC
    movk    x1, #0xCCCC, lsl #16
    movk    x1, #0xCCCC, lsl #32
    movk    x1, #0x0CCC, lsl #48
    cmp     x15, x1
    b.hi    .Lit_bad
    b.ne    .Lit_tz_mul
    cmp     w17, #7
    b.hi    .Lit_bad
.Lit_tz_mul:
    mov     x1, #10
    madd    x15, x15, x1, x17
    add     x16, x16, #1
    add     x14, x14, #1
    b       .Lit_tz_digit
.Lit_tz_done:
    cbz     x16, .Lit_bad            // знак без цифр
    mov     x1, #100
    udiv    x2, x15, x1              // часы и минуты пояса, как в git
    msub    x3, x2, x1, x15          // минуты
    mov     x4, #3600
    mul     x5, x2, x4
    umulh   x6, x2, x4
    cbnz    x6, .Lit_bad             // часы*3600 не влезли
    mov     x4, #60
    madd    x5, x3, x4, x5           // смещение в секундах
    cbnz    x24, .Lit_tz_neg
    str     x5, [x23, #8]
    b       .Lit_tz_stored
.Lit_tz_neg:
    neg     x5, x5
    str     x5, [x23, #8]
.Lit_tz_stored:
    mov     x1, #1
    str     x1, [x23, #16]           // пояс в строке был
    b       .Lit_ok
.Lit_ok:
    mov     x0, #1
    b       .Lit_ret
.Lit_next:
    mov     x11, x9
    cmp     x11, x10
    b.hs    .Lit_zero
    add     x11, x11, #1             // через '\n'
    b       .Lit_line
.Lit_zero:
.Lit_bad:
    mov     x0, #0
    str     xzr, [x23]
    str     xzr, [x23, #8]
    str     xzr, [x23, #16]
.Lit_ret:
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
ident_time_end:

// Секунды + пояс -> текст календарной даты (правила git 2.53.0, LC_ALL=C).
// Запрос: {0: секунды (int64), 8: пояс в секундах (int64), 16: 1 — пояс был,
//          24: буфер, 32: вместимость (нужна не меньше 64), 40: вид:
//            0 — «Www Mmm D HH:MM:SS YYYY +hhmm»; 1 — «YYYY-MM-DD»;
//            2 — только пояс «+hhmm»}.
// x0 = длина текста без NUL (NUL пишется); -1 — вместимости меньше 64;
// -2 — дату не представить (локальное время раньше эпохи).
// Кадр: [0] дни, [8] секунды суток, [16] era, [32] doe, [40] yoe,
// [48] год до поправки, [56] doy, [64] mp, [72] день, [80] месяц,
// [88] год, [96] день недели, [104] часы, [112] минуты, [120] секунды,
// [128] |часы пояса|, [136] |минуты пояса|.
    .global ident_calendar
    .global ident_calendar_end

ident_calendar:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    sub     sp, sp, #160
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // буфер
    ldr     x21, [x19, #32]          // вместимость
    mov     x22, #0                  // курсор
    cmp     x21, #64
    b.lo    .Lic_small
    ldr     x23, [x19, #40]          // вид
    cmp     x23, #2
    b.eq    .Lic_off_only
    // локальное время = секунды + (пояс, если он был)
    ldr     x9, [x19]
    mov     x10, #0
    ldr     x11, [x19, #16]
    cbz     x11, .Lic_no_off
    ldr     x10, [x19, #8]
.Lic_no_off:
    add     x9, x9, x10
    tbnz    x9, #63, .Lic_unrep       // до эпохи git пишет fatal
    // дни = локальное / 86400, секунды суток = остаток
    movz    x10, #0x5180
    movk    x10, #0x0001, lsl #16
    udiv    x11, x9, x10
    msub    x12, x11, x10, x9
    str     x11, [sp, #0]
    str     x12, [sp, #8]
    movz    x10, #0xFA6C              // 719468: гражданская дата из числа дней
    movk    x10, #0x000A, lsl #16
    add     x9, x11, x10              // (Hinnant)
    tbnz    x9, #63, .Lic_unrep
    movz    x10, #0x3AB1
    movk    x10, #0x0002, lsl #16
    udiv    x11, x9, x10
    msub    x12, x11, x10, x9
    str     x11, [sp, #16]            // era
    str     x12, [sp, #32]            // doe
    // yoe = (doe - doe/1460 + doe/36524 - doe/146096) / 365
    ldr     x8, [sp, #32]
    mov     x9, #1460
    udiv    x10, x8, x9
    mov     x13, x8
    sub     x13, x13, x10
    mov     x9, #36524
    udiv    x10, x8, x9
    add     x13, x13, x10
    movz    x9, #0x3AB0
    movk    x9, #0x0002, lsl #16
    udiv    x10, x8, x9
    sub     x13, x13, x10
    mov     x9, #365
    udiv    x13, x13, x9
    str     x13, [sp, #40]            // yoe
    // год = yoe + era*400
    ldr     x9, [sp, #16]
    mov     x10, #400
    madd    x9, x9, x10, x13
    str     x9, [sp, #48]
    // doy = doe - (365*yoe + yoe/4 - yoe/100)
    mov     x10, #365
    mul     x11, x13, x10
    lsr     x12, x13, #2
    add     x11, x11, x12
    mov     x10, #100
    udiv    x12, x13, x10
    sub     x11, x11, x12
    ldr     x9, [sp, #32]
    sub     x9, x9, x11
    str     x9, [sp, #56]             // doy
    // mp = (5*doy + 2)/153
    mov     x10, #5
    mul     x11, x9, x10
    add     x11, x11, #2
    mov     x10, #153
    udiv    x12, x11, x10
    str     x12, [sp, #64]            // mp
    // день = doy - (153*mp + 2)/5 + 1
    mov     x10, #153
    mul     x11, x12, x10
    add     x11, x11, #2
    mov     x10, #5
    udiv    x11, x11, x10
    ldr     x9, [sp, #56]
    sub     x9, x9, x11
    add     x9, x9, #1
    str     x9, [sp, #72]             // день месяца
    // месяц = mp + (mp < 10 ? 3 : -9); год += (месяц <= 2)
    ldr     x9, [sp, #64]
    cmp     x9, #10
    b.hs    .Lic_mp_late
    add     x9, x9, #3
    b       .Lic_mp_done
.Lic_mp_late:
    sub     x9, x9, #9
.Lic_mp_done:
    str     x9, [sp, #80]             // месяц
    ldr     x10, [sp, #48]
    cmp     x9, #2
    b.hi    .Lic_year_done
    add     x10, x10, #1
.Lic_year_done:
    str     x10, [sp, #88]            // год
    // день недели = (дни + 4) % 7 (1970-01-01 — четверг)
    ldr     x9, [sp, #0]
    add     x9, x9, #4
    mov     x10, #7
    udiv    x11, x9, x10
    msub    x11, x11, x10, x9
    str     x11, [sp, #96]
    // --- вид 1: «YYYY-MM-DD» ---
    cmp     x23, #1
    b.ne    .Lic_full
    ldr     x0, [sp, #88]
    mov     x1, #1
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w9, #0x2D
    strb    w9, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #80]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w9, #0x2D
    strb    w9, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #72]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    b       .Lic_finish
    // --- вид 0: «Www Mmm D HH:MM:SS YYYY +hhmm» ---
.Lic_full:
    adrp    x9, ic_weekdays
    add     x9, x9, :lo12:ic_weekdays
    ldr     x10, [sp, #96]
    mov     x11, #3
    mul     x10, x10, x11
    add     x9, x9, x10
    ldrb    w11, [x9]
    strb    w11, [x20, x22]
    ldrb    w11, [x9, #1]
    add     x12, x22, #1
    strb    w11, [x20, x12]
    ldrb    w11, [x9, #2]
    add     x12, x22, #2
    strb    w11, [x20, x12]
    add     x22, x22, #3
    mov     w11, #0x20
    strb    w11, [x20, x22]
    add     x22, x22, #1
    adrp    x9, ic_months
    add     x9, x9, :lo12:ic_months
    ldr     x10, [sp, #80]
    sub     x10, x10, #1
    mov     x11, #3
    mul     x10, x10, x11
    add     x9, x9, x10
    ldrb    w11, [x9]
    strb    w11, [x20, x22]
    ldrb    w11, [x9, #1]
    add     x12, x22, #1
    strb    w11, [x20, x12]
    ldrb    w11, [x9, #2]
    add     x12, x22, #2
    strb    w11, [x20, x12]
    add     x22, x22, #3
    mov     w11, #0x20
    strb    w11, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #72]
    mov     x1, #1
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w11, #0x20
    strb    w11, [x20, x22]
    add     x22, x22, #1
    // часы, минуты, секунды суток
    ldr     x9, [sp, #8]
    mov     x10, #3600
    udiv    x11, x9, x10
    msub    x12, x11, x10, x9
    str     x11, [sp, #104]           // часы
    mov     x10, #60
    udiv    x11, x12, x10
    msub    x12, x11, x10, x12
    str     x11, [sp, #112]           // минуты
    str     x12, [sp, #120]           // секунды
    ldr     x0, [sp, #104]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w11, #0x3A
    strb    w11, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #112]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w11, #0x3A
    strb    w11, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #120]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    mov     w11, #0x20
    strb    w11, [x20, x22]
    add     x22, x22, #1
    ldr     x0, [sp, #88]
    mov     x1, #1
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    // --- пояс: «%+05d» от числа hhmm ---
    mov     w11, #0x20
    strb    w11, [x20, x22]
    add     x22, x22, #1
.Lic_off_only:
    ldr     x9, [x19, #8]             // пояс в секундах
    ldr     x10, [x19, #16]           // был ли пояс
    cbz     x10, .Lic_off_zero
    mov     x11, #3600
    sdiv    x12, x9, x11              // часы (к нулю)
    msub    x13, x12, x11, x9         // остаток
    str     x12, [sp, #128]
    mov     x11, #60
    sdiv    x14, x13, x11             // минуты
    str     x14, [sp, #136]
    b       .Lic_off_sign
.Lic_off_zero:
    str     xzr, [sp, #128]
    str     xzr, [sp, #136]
.Lic_off_sign:
    ldr     x12, [sp, #128]
    mov     x15, #100
    mul     x12, x12, x15
    ldr     x14, [sp, #136]
    add     x12, x12, x14             // число hhmm со знаком
    cmp     x12, #0
    b.lt    .Lic_off_minus
    mov     w11, #0x2B                // '+'
    b       .Lic_off_sign_done
.Lic_off_minus:
    mov     w11, #0x2D                // '-'
.Lic_off_sign_done:
    strb    w11, [x20, x22]
    add     x22, x22, #1
    ldr     x12, [sp, #128]
    cmp     x12, #0
    b.ge    .Lic_off_h_ok
    neg     x12, x12
.Lic_off_h_ok:
    str     x12, [sp, #128]
    ldr     x14, [sp, #136]
    cmp     x14, #0
    b.ge    .Lic_off_m_ok
    neg     x14, x14
.Lic_off_m_ok:
    str     x14, [sp, #136]
    ldr     x0, [sp, #128]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
    ldr     x0, [sp, #136]
    mov     x1, #2
    mov     x2, x20
    mov     x3, x22
    bl      .Lic_emit
    mov     x22, x0
.Lic_finish:
    strb    wzr, [x20, x22]           // NUL после текста
    mov     x0, x22
    b       .Lic_ret
.Lic_small:
    mov     x0, #-1
    b       .Lic_ret
.Lic_unrep:
    mov     x0, #-2
.Lic_ret:
    add     sp, sp, #160
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret

// .Lic_emit: x0 = число, x1 = минимум цифр, x2 = буфер, x3 = курсор ->
// x0 = новый курсор. Заполнение нулями до x1 цифр.
.Lic_emit:
    stp     x29, x30, [sp, #-16]!
    sub     sp, sp, #32
    add     x9, sp, #32               // конец заготовки
    mov     x10, x0                   // значение
    mov     x11, #0                   // число цифр
.Lice_digits:
    mov     x12, #10
    udiv    x13, x10, x12
    msub    x14, x13, x12, x10        // остаток
    add     w14, w14, #0x30
    sub     x9, x9, #1
    strb    w14, [x9]
    add     x11, x11, #1
    mov     x10, x13
    cbnz    x10, .Lice_digits
.Lice_pad:
    cmp     x11, x1
    b.hs    .Lice_copy
    sub     x9, x9, #1
    mov     w14, #0x30
    strb    w14, [x9]
    add     x11, x11, #1
    b       .Lice_pad
.Lice_copy:
    mov     x15, #0
.Lice_copy_loop:
    cmp     x15, x11
    b.hs    .Lice_done
    ldrb    w16, [x9, x15]
    strb    w16, [x2, x3]
    add     x3, x3, #1
    add     x15, x15, #1
    b       .Lice_copy_loop
.Lice_done:
    mov     x0, x3
    add     sp, sp, #32
    ldp     x29, x30, [sp], #16
    ret
ident_calendar_end:

// Таблица «уже видели»: x0 = 1 был / 0 вставлен / -1 полна.
    .global hist_seen
    .global hist_seen_end

hist_seen:
    cbz     x0, .Lhs_none             // нулевой запрос
    ldr     x9, [x0]                  // таблица
    ldr     x10, [x0, #8]             // число бит
    mov     x11, #1
    lsl     x11, x11, x10             // ёмкость 2^n записей
    sub     x12, x11, #1              // маска младших n бит
    ldr     x13, [x0, #16]            // первые 8 байт SHA как big-endian
    rev     x13, x13
    and     x13, x13, x12             // номер гнезда
    mov     x14, #0                   // просмотрено гнёзд
.Lhs_probe:
    mov     x15, #24
    mul     x15, x13, x15
    add     x15, x15, x9              // запись таблицы
    ldr     w16, [x15, #20]
    cbz     w16, .Lhs_insert          // свободное гнездо
    ldr     x16, [x0, #16]            // ключ: полное сравнение 20 байт
    ldr     x17, [x15]
    cmp     x16, x17
    b.ne    .Lhs_next
    ldr     x16, [x0, #24]
    ldr     x17, [x15, #8]
    cmp     x16, x17
    b.ne    .Lhs_next
    ldr     w16, [x0, #32]
    ldr     w17, [x15, #16]
    cmp     w16, w17
    b.ne    .Lhs_next
    mov     x0, #1                    // уже был
    ret
.Lhs_next:
    add     x13, x13, #1
    and     x13, x13, x12             // линейное пробирование
    add     x14, x14, #1
    cmp     x14, x11
    b.lo    .Lhs_probe
.Lhs_none:
    mov     x0, #-1                   // таблица полна
    ret
.Lhs_insert:
    ldr     x16, [x0, #16]
    str     x16, [x15]
    ldr     x16, [x0, #24]
    str     x16, [x15, #8]
    ldr     w16, [x0, #32]
    str     w16, [x15, #16]
    mov     w16, #1
    str     w16, [x15, #20]           // занято
    mov     x0, #0
    ret
hist_seen_end:

// Постановка в очередь: x0 = 1 добавлено / 0 полна / -1 нулевой запрос.
    .global hist_pq_push
    .global hist_pq_push_end

hist_pq_push:
    cbz     x0, .Lhp_null             // нулевой запрос
    ldr     x9, [x0]                  // очередь
    ldr     x10, [x9, #8]             // занято записей
    ldr     x11, [x9]
    cmp     x10, x11
    b.hs    .Lhp_full                 // места нет
    ldr     x12, [x0, #8]             // время нового коммита
    add     x13, x9, #16              // записи по 28 байт
    mov     x14, #0                   // гнездо под вставку
.Lhp_find:
    cmp     x14, x10
    b.hs    .Lhp_shift                // все старше — в конец
    mov     x15, #28
    mul     x15, x14, x15
    ldr     x16, [x13, x15]
    cmp     x16, x12
    b.lt    .Lhp_shift                // первый, кто старше — сюда
    add     x14, x14, #1
    b       .Lhp_find
.Lhp_shift:
    mov     x15, x10                  // сдвигаем с конца
.Lhp_move:
    cmp     x15, x14
    b.ls    .Lhp_place
    mov     x16, #28
    mul     x16, x15, x16
    add     x17, x13, x16             // &запись[x15]
    ldr     x1, [x17, #-28]
    str     x1, [x17]
    ldr     x1, [x17, #-20]
    str     x1, [x17, #8]
    ldr     x1, [x17, #-12]
    str     x1, [x17, #16]
    ldr     w1, [x17, #-4]
    str     w1, [x17, #24]
    sub     x15, x15, #1
    b       .Lhp_move
.Lhp_place:
    mov     x15, #28
    mul     x15, x14, x15
    add     x15, x13, x15             // &запись[гнездо]
    str     x12, [x15]
    ldr     x16, [x0, #16]
    str     x16, [x15, #8]
    ldr     x16, [x0, #24]
    str     x16, [x15, #16]
    ldr     w16, [x0, #32]
    str     w16, [x15, #24]
    add     x10, x10, #1
    str     x10, [x9, #8]             // занято стало на одну больше
    mov     x0, #1
    ret
.Lhp_full:
    mov     x0, #0
    ret
.Lhp_null:
    mov     x0, #-1
    ret
hist_pq_push_end:

// Извлечение из очереди: x0 = 1 достали / 0 пусто.
    .global hist_pq_pop
    .global hist_pq_pop_end

hist_pq_pop:
    cbz     x0, .Lhq_empty            // нулевой запрос
    ldr     x9, [x0]                  // очередь
    ldr     x10, [x9, #8]             // занято записей
    cbz     x10, .Lhq_empty           // очередь пуста
    add     x13, x9, #16              // записи по 28 байт
    ldr     x12, [x13]                // время головы
    ldr     x14, [x0, #8]
    str     x12, [x14]
    ldr     x14, [x0, #16]            // буфер SHA на 20 байт
    ldr     x12, [x13, #8]
    str     x12, [x14]
    ldr     x12, [x13, #16]
    str     x12, [x14, #8]
    ldr     w12, [x13, #24]
    str     w12, [x14, #16]
    sub     x10, x10, #1
    str     x10, [x9, #8]             // занято стало на одну меньше
    mov     x15, #0
.Lhq_move:
    cmp     x15, x10
    b.hs    .Lhq_done
    mov     x16, #28
    mul     x16, x15, x16
    add     x17, x13, x16             // &запись[x15]
    ldr     x1, [x17, #28]
    str     x1, [x17]
    ldr     x1, [x17, #36]
    str     x1, [x17, #8]
    ldr     x1, [x17, #44]
    str     x1, [x17, #16]
    ldr     w1, [x17, #52]
    str     w1, [x17, #24]
    add     x15, x15, #1
    b       .Lhq_move
.Lhq_done:
    mov     x0, #1
    ret
.Lhq_empty:
    mov     x0, #0
    ret
hist_pq_pop_end:

    .section .rodata
    .align 4

// Таблицы имён для ident_calendar: по три байта на запись, без NUL.
    .global ic_weekdays
    .global ic_months
ic_weekdays:    .ascii "SunMonTueWedThuFriSat"
ic_months:      .ascii "JanFebMarAprMayJunJulAugSepOctNovDec"

    .section .note.GNU-stack,"",%progbits
