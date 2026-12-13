/* C-тест обёрток ядра со структурным выходом (src/capi.S, партия 7).
 *
 * Обёртки зовутся из C ровно так, как их зовёт драйвер minigit/minigit.c:
 * запрос — указатель на структуру, раскладку которой задаёт kernel.h
 * основного проекта. Тест проверяет, что на AArch64 (AAPCS64) каждая обёртка
 * перекладывает регистры ядра в те же поля и возвращает те же коды, что
 * x86-64 версия (src/capi.asm): сверяются коды возврата, все поля структур
 * результата, курсоры «вход и выход», битые запросы и печать «PASS».
 *
 * Данные строятся в памяти — файлов и системных вызовов тест не делает
 * (кроме printf), поэтому он идёт под qemu-aarch64 без sysroot.
 *
 * Сборка и запуск: make test-capi (aarch64-linux-gnu-gcc + qemu-aarch64).
 */
#include <stdio.h>
#include <string.h>
#include <stdint.h>

#include "kernel.h"

static int fails = 0;
static int cases = 0;

#define CHECK(cond) do { \
    cases++; \
    if (!(cond)) { \
        fails++; \
        printf("FAIL строка %d: %s\n", __LINE__, #cond); \
    } \
} while (0)

#define CHECK_MSG(cond, msg) do { \
    cases++; \
    if (!(cond)) { \
        fails++; \
        printf("FAIL строка %d: %s (%s)\n", __LINE__, #cond, msg); \
    } \
} while (0)

static const char hex_a[41] = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
static const char hex_b[41] = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
static const char hex_c[41] = "cccccccccccccccccccccccccccccccccccccccc";
static const char hex_d[41] = "dddddddddddddddddddddddddddddddddddddddd";

/* --- odb_idx_find_s ---------------------------------------------------- */
static void test_idx_find(void) {
    struct kernel_idx_entry ent;
    char idx[256];
    long rc;

    strcpy(idx, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 100 200\n"
                "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 3 300 400\n");
    odb_idx_find_s_request req = { 0, 0, 0, 0 };
    req.idx = (uint64_t)idx;
    req.idx_len = strlen(idx);
    req.hex = (uint64_t)hex_b;
    req.out = (uint64_t)&ent;
    memset(&ent, 0, sizeof ent);
    rc = odb_idx_find_s(&req);
    CHECK(rc == 1);
    CHECK(ent.found == 1);
    CHECK(ent.type == 3);
    CHECK(ent.offset == 300);
    CHECK(ent.size == 400);

    /* объекта нет — 0 и поля с нулями от ядра */
    req.hex = (uint64_t)hex_c;
    memset(&ent, 0xff, sizeof ent);
    rc = odb_idx_find_s(&req);
    CHECK(rc == 0);
    CHECK(ent.found == 0);

    /* неверная строка прекращает поиск: -1 */
    strcpy(idx, "это не строка индекса\n");
    req.idx_len = strlen(idx);
    req.hex = (uint64_t)hex_a;
    rc = odb_idx_find_s(&req);
    CHECK(rc == -1);
    CHECK(ent.found == -1);
}

/* --- odb_idx_hash_find_s ----------------------------------------------- */
static void test_idx_hash_find(void) {
    char idx[256];
    uint64_t table[16];
    struct kernel_idx_entry ent;
    long ins, rc;

    strcpy(idx, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 1 100 200\n"
                "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 2 300 400\n"
                "dddddddddddddddddddddddddddddddddddddddd 4 500 600\n");
    odb_idx_hash_build_request breq = { 0, 0, 0, 0 };
    breq.idx = (uint64_t)idx;
    breq.idx_len = strlen(idx);
    breq.table = (uint64_t)table;
    breq.bits = 4;
    ins = odb_idx_hash_build(&breq);
    CHECK_MSG(ins == 3, "таблица строится по всем строкам");

    odb_idx_hash_find_s_request req = { 0, 0, 0, 0, 0, 0 };
    req.idx = (uint64_t)idx;
    req.idx_len = strlen(idx);
    req.table = (uint64_t)table;
    req.bits = 4;
    req.hex = (uint64_t)hex_d;
    req.out = (uint64_t)&ent;
    memset(&ent, 0, sizeof ent);
    rc = odb_idx_hash_find_s(&req);
    CHECK(rc == 1);
    CHECK(ent.found == 1);
    CHECK(ent.type == 4);
    CHECK(ent.offset == 500);
    CHECK(ent.size == 600);

    req.hex = (uint64_t)hex_c;   /* объекта нет */
    rc = odb_idx_hash_find_s(&req);
    CHECK(rc == 0);
    CHECK(ent.found == 0);
}

/* --- tree_next_entry_s ------------------------------------------------- */
static void test_tree(void) {
    unsigned char body[64];
    uint64_t cursor = 0;
    struct kernel_tree_entry ent;
    size_t off = 0;

    memset(body, 0, sizeof body);
    memcpy(body, "100644 a.txt", 12);
    body[12] = 0;
    for (int i = 0; i < 20; i++) body[13 + i] = (unsigned char)(0x10 + i);
    off = 33;
    memcpy(body + off, "40000 d", 7);
    body[off + 7] = 0;
    for (int i = 0; i < 20; i++) body[off + 8 + i] = (unsigned char)(0x20 + i);
    off += 28;

    tree_next_entry_s_request req = { 0, 0, 0, 0 };
    req.body = (uint64_t)body;
    req.len = off;
    req.cursor = (uint64_t)&cursor;
    req.out = (uint64_t)&ent;

    long rc = tree_next_entry_s(&req);
    CHECK(rc == 1);
    CHECK(ent.name == (uint64_t)(body + 7));
    CHECK(ent.name_len == 5);
    CHECK(ent.mode == 0100644);
    CHECK(ent.sha == (uint64_t)(body + 13));
    CHECK(cursor == (uint64_t)(body + 33));

    rc = tree_next_entry_s(&req);
    CHECK(rc == 1);
    CHECK(ent.name_len == 1);
    CHECK(ent.mode == 0040000);
    CHECK(memcmp((void *)ent.name, "d", 1) == 0);

    rc = tree_next_entry_s(&req);
    CHECK(rc == 0);
    CHECK(ent.name == 0);

    /* не дерево — -1 */
    uint64_t cur0 = 0;
    req.body = (uint64_t)"xxxxxx";
    req.len = 6;
    req.cursor = (uint64_t)&cur0;
    rc = tree_next_entry_s(&req);
    CHECK(rc == -1);
    CHECK(ent.name == (uint64_t)-1);
}

/* --- ref_parse_loose_s ------------------------------------------------- */
static void test_ref_parse_loose(void) {
    char content[128];
    unsigned char sha[20];
    struct kernel_loose_ref out;
    ref_parse_loose_s_request req = { 0, 0, 0, 0 };

    /* вид 1: 40 hex и перевод строки */
    memcpy(content, hex_a, 40);
    content[40] = '\n';
    req.content = (uint64_t)content;
    req.len = 41;
    req.sha = (uint64_t)sha;
    req.out = (uint64_t)&out;
    memset(&out, 0xff, sizeof out);
    long rc = ref_parse_loose_s(&req);
    CHECK(rc == 1);
    CHECK(out.kind == 1);
    CHECK(out.target == 0);
    CHECK(out.target_len == 0);
    CHECK(sha[0] == 0xaa && sha[19] == 0xaa);

    /* вид 2: символическая ссылка */
    const char *sym = "ref: refs/heads/main\n";
    req.content = (uint64_t)sym;
    req.len = strlen(sym);
    memset(&out, 0xff, sizeof out);
    rc = ref_parse_loose_s(&req);
    CHECK(rc == 2);
    CHECK(out.kind == 2);
    CHECK(out.target_len == strlen("refs/heads/main"));
    CHECK(memcmp((void *)out.target, "refs/heads/main", out.target_len) == 0);

    /* вид 0: не ссылка */
    req.content = (uint64_t)"мусор";
    req.len = strlen("мусор");
    memset(&out, 0xff, sizeof out);
    rc = ref_parse_loose_s(&req);
    CHECK(rc == 0);
    CHECK(out.kind == 0);
    CHECK(out.target == 0);
    CHECK(out.target_len == 0);
}

/* --- refs_next_packed_s ------------------------------------------------ */
static void test_refs_next_packed(void) {
    char packed[512];
    uint64_t cursor = 0;
    struct kernel_packed_ref out;
    refs_next_packed_s_request req = { 0, 0, 0, 0 };

    snprintf(packed, sizeof packed,
             "# pack-refs with: peeled fully-peeled sorted \n"
             "%s refs/heads/main\n"
             "^%s\n"
             "%s refs/tags/v1\n",
             hex_a, hex_d, hex_b);
    req.packed = (uint64_t)packed;
    req.len = strlen(packed);
    req.cursor = (uint64_t)&cursor;
    req.out = (uint64_t)&out;

    long rc = refs_next_packed_s(&req);
    CHECK(rc == 1);
    CHECK(memcmp((void *)out.hex, hex_a, 40) == 0);
    CHECK(out.name_len == strlen("refs/heads/main"));
    CHECK(memcmp((void *)out.name, "refs/heads/main", out.name_len) == 0);

    rc = refs_next_packed_s(&req);
    CHECK(rc == 1);
    CHECK(memcmp((void *)out.hex, hex_b, 40) == 0);
    CHECK(memcmp((void *)out.name, "refs/tags/v1", out.name_len) == 0);

    rc = refs_next_packed_s(&req);
    CHECK(rc == 0);
    CHECK(out.hex == 0);
    CHECK(out.name == 0);
    CHECK(out.name_len == 0);
}

/* --- commit_next_parent_s ---------------------------------------------- */
static void test_commit_parents(void) {
    char body[512];
    uint64_t cursor = 0;
    struct kernel_parent out;
    commit_next_parent_s_request req = { 0, 0, 0, 0 };

    snprintf(body, sizeof body,
             "tree %s\n"
             "parent %s\n"
             "author A <a@b> 1700000000 +0000\n"
             "committer A <a@b> 1700000000 +0000\n"
             "\n"
             "parent %s\n", hex_a, hex_b, hex_c);
    req.body = (uint64_t)body;
    req.len = strlen(body);
    req.cursor = (uint64_t)&cursor;
    req.out = (uint64_t)&out;

    long rc = commit_next_parent_s(&req);
    CHECK(rc == 1);
    CHECK(memcmp((void *)out.hex, hex_b, 40) == 0);

    /* второй "parent" в сообщении родителем не считается */
    rc = commit_next_parent_s(&req);
    CHECK(rc == 0);
    CHECK(out.hex == 0);
    CHECK(cursor == strlen(body));
}

/* --- tag_field_s ------------------------------------------------------- */
static void test_tag_field(void) {
    char body[512];
    struct kernel_field out;
    tag_field_s_request req = { 0, 0, 0, 0, 0 };

    snprintf(body, sizeof body,
             "object %s\n"
             "type commit\n"
             "tag v1.0\n"
             "tagger T <t@t> 1700000000 +0000\n"
             "\n"
             "сообщение\n", hex_a);
    req.body = (uint64_t)body;
    req.len = strlen(body);
    req.out = (uint64_t)&out;

    req.keyword = (uint64_t)"tag";
    req.keyword_len = 3;
    long rc = tag_field_s(&req);
    CHECK(rc == 1);
    CHECK(out.len == 4);
    CHECK(memcmp((void *)out.value, "v1.0", 4) == 0);

    req.keyword = (uint64_t)"type";
    req.keyword_len = 4;
    rc = tag_field_s(&req);
    CHECK(rc == 1);
    CHECK(out.len == 6);
    CHECK(memcmp((void *)out.value, "commit", 6) == 0);

    req.keyword = (uint64_t)"nope";
    req.keyword_len = 4;
    rc = tag_field_s(&req);
    CHECK(rc == 0);
    CHECK(out.value == 0);
}

/* --- ref_short_name_s -------------------------------------------------- */
static void test_ref_short_name(void) {
    struct kernel_field out;
    ref_short_name_s_request req = { 0, 0, 0 };
    const char *name = "refs/heads/main";

    req.name = (uint64_t)name;
    req.len = strlen(name);
    req.out = (uint64_t)&out;
    long rc = ref_short_name_s(&req);
    CHECK(rc == 1);
    CHECK(out.len == 4);
    CHECK(memcmp((void *)out.value, "main", 4) == 0);

    req.name = (uint64_t)"nope";     /* нет '/' — имя неверно */
    req.len = 4;
    rc = ref_short_name_s(&req);
    CHECK(rc == 0);
    CHECK(out.value == 0);
    CHECK(out.len == 0);
}

/* --- tag_target_s ------------------------------------------------------ */
static void test_tag_target(void) {
    char body[512];
    unsigned char sha[20];
    uint64_t type_out = 0;
    tag_target_s_request req = { 0, 0, 0, 0 };

    snprintf(body, sizeof body,
             "object %s\n"
             "type blob\n"
             "tag v2\n"
             "tagger T <t@t> 1700000000 +0000\n"
             "\n"
             "msg\n", hex_c);
    req.body = (uint64_t)body;
    req.len = strlen(body);
    req.sha = (uint64_t)sha;
    req.type_out = (uint64_t)&type_out;
    long rc = tag_target_s(&req);
    CHECK(rc == 1);
    CHECK(type_out == OBJ_BLOB);
    CHECK(sha[0] == 0xcc && sha[19] == 0xcc);

    /* не тег — 0 */
    req.body = (uint64_t)"не тег";
    req.len = strlen("не тег");
    rc = tag_target_s(&req);
    CHECK(rc == 0);
}

/* --- odb_resolve_deref_s ----------------------------------------------- */
struct deref_ctx {
    const char *tag_body;
    uint64_t tag_len;
    const char *commit_body;
    uint64_t commit_len;
};

static long deref_cb(void *ctx, uint64_t offset, void *buf, uint64_t len) {
    struct deref_ctx *c = ctx;
    const char *src;
    uint64_t src_len;
    if (offset == 0) {
        src = c->tag_body; src_len = c->tag_len;
    } else {
        src = c->commit_body; src_len = c->commit_len;
    }
    if (len < src_len) return -1;
    memcpy(buf, src, src_len);
    return (long)src_len;
}

static void test_resolve_deref(void) {
    char tag[512], commit[512], idx[2048];
    uint64_t table[16];
    unsigned char sha[20];
    uint64_t type_out = 0;
    struct deref_ctx ctx;

    snprintf(commit, sizeof commit,
             "tree %s\n"
             "author A <a@b> 1700000000 +0000\n"
             "committer A <a@b> 1700000000 +0000\n"
             "\n"
             "коммит\n", hex_a);
    snprintf(tag, sizeof tag,
             "object %s\n"
             "type commit\n"
             "tag v9\n"
             "tagger T <t@t> 1700000000 +0000\n"
             "\n"
             "тег\n", hex_c);

    /* objects.idx: тег по смещению 0, коммит — сразу за ним */
    snprintf(idx, sizeof idx,
             "dddddddddddddddddddddddddddddddddddddddd 4 0 %lu\n"
             "%s 1 %lu %lu\n",
             (unsigned long)strlen(tag), hex_c,
             (unsigned long)strlen(tag), (unsigned long)strlen(commit));

    odb_idx_hash_build_request breq = { 0, 0, 0, 0 };
    breq.idx = (uint64_t)idx;
    breq.idx_len = strlen(idx);
    breq.table = (uint64_t)table;
    breq.bits = 4;
    CHECK(odb_idx_hash_build(&breq) == 2);

    ctx.tag_body = tag;
    ctx.tag_len = strlen(tag);
    ctx.commit_body = commit;
    ctx.commit_len = strlen(commit);

    odb_resolve_deref_s_request req = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    req.idx = (uint64_t)idx;
    req.idx_len = strlen(idx);
    req.table = (uint64_t)table;
    req.bits = 4;
    req.hex = (uint64_t)hex_d;          /* объект-тег */
    req.sha = (uint64_t)sha;
    req.steps = 4;
    req.cb = (uint64_t)(uintptr_t)deref_cb;
    req.ctx = (uint64_t)&ctx;
    req.buf = (uint64_t)tag;            /* буфер тела тега */
    req.cap = sizeof tag;
    req.type_out = (uint64_t)&type_out;

    long rc = odb_resolve_deref_s(&req);
    CHECK(rc == 1);
    CHECK(type_out == OBJ_COMMIT);
    CHECK(sha[0] == 0xcc && sha[19] == 0xcc);

    /* объекта нет — 0 */
    req.hex = (uint64_t)hex_b;
    rc = odb_resolve_deref_s(&req);
    CHECK(rc == 0);
}

/* --- inflate_lim_s и obj_parse_header_s -------------------------------- */
static const char sample[] = "hello, world! 1234567890";

static void test_inflate(void) {
    unsigned char z[256];
    unsigned char out[256];
    struct kernel_inflate_result res;
    inflate_lim_s_request req = { 0, 0, 0, 0, 0 };
    long zlen = deflate_fixed(sample, sizeof sample - 1, z);
    CHECK(zlen > 0);

    memset(out, 0xee, sizeof out);
    memset(&res, 0xff, sizeof res);
    req.stream = (uint64_t)z;
    req.len = (uint64_t)zlen;
    req.out = (uint64_t)out;
    req.cap = sizeof out;
    req.result = (uint64_t)&res;
    long rc = inflate_lim_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == (long)(sizeof sample - 1));
    CHECK(res.inf_err == 0);
    CHECK(res.end == (uint64_t)(z + zlen));
    CHECK(memcmp(out, sample, sizeof sample - 1) == 0);

    /* малая вместимость: -2 и inf_err = 9 */
    memset(&res, 0xff, sizeof res);
    req.cap = 5;
    rc = inflate_lim_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == -2);
    CHECK(res.inf_err == 9);

    /* хвост за потоком ошибкой не считается */
    unsigned char tail[300];
    memcpy(tail, z, zlen);
    memset(tail + zlen, 0x33, 20);
    req.stream = (uint64_t)tail;
    req.len = (uint64_t)zlen + 20;
    req.out = (uint64_t)out;
    req.cap = sizeof out;
    memset(&res, 0xff, sizeof res);
    rc = inflate_lim_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == (long)(sizeof sample - 1));
    CHECK(res.end == (uint64_t)(tail + zlen));

    /* битый запрос: нулевой поток / буфер / результат */
    req.stream = 0;
    CHECK(inflate_lim_s(&req) == -1);
    req.stream = (uint64_t)z;
    req.out = 0;
    CHECK(inflate_lim_s(&req) == -1);
    req.out = (uint64_t)out;
    req.result = 0;
    CHECK(inflate_lim_s(&req) == -1);
}

static void test_obj_header(void) {
    char data[64];
    struct kernel_obj_header hdr;
    obj_parse_header_s_request req = { 0, 0, 0 };

    memcpy(data, "commit 12", 9);
    data[9] = 0;
    memcpy(data + 10, "hello, world", 12);
    req.data = (uint64_t)data;
    req.len = 22;
    req.out = (uint64_t)&hdr;
    long rc = obj_parse_header_s(&req);
    CHECK(rc == 0);
    CHECK(hdr.type == 1);
    CHECK(hdr.offset == 10);

    memcpy(data, "commi 12", 8);
    data[8] = 0;
    req.len = 9;
    rc = obj_parse_header_s(&req);
    CHECK(rc == 0);
    CHECK(hdr.type == 0);

    req.data = 0;
    CHECK(obj_parse_header_s(&req) == -1);
    req.data = (uint64_t)data;
    req.out = 0;
    CHECK(obj_parse_header_s(&req) == -1);
}

/* --- pack_*: заголовок пака и записи ----------------------------------- */
static void be32(unsigned char *p, uint32_t v) {
    p[0] = (unsigned char)(v >> 24);
    p[1] = (unsigned char)(v >> 16);
    p[2] = (unsigned char)(v >> 8);
    p[3] = (unsigned char)v;
}

static void test_pack_frames(void) {
    unsigned char pack[64];
    struct kernel_pack_header hdr;
    struct kernel_pack_entry ent;
    struct kernel_pack_ofs ofs;
    struct kernel_pack_ref ref;

    memset(pack, 0, sizeof pack);
    memcpy(pack, "PACK", 4);
    be32(pack + 4, 2);
    be32(pack + 8, 7);
    pack_read_header_s_request hreq = { 0, 0, 0 };
    hreq.pack = (uint64_t)pack;
    hreq.len = 32;
    hreq.out = (uint64_t)&hdr;
    long rc = pack_read_header_s(&hreq);
    CHECK(rc == 0);
    CHECK(hdr.ok == 1);
    CHECK(hdr.version == 2);
    CHECK(hdr.objects == 7);

    pack[0] = 'X';
    rc = pack_read_header_s(&hreq);
    CHECK(rc == 0);
    CHECK(hdr.ok == 0);
    pack[0] = 'P';

    /* заголовок записи: тип 3 (blob), размер 4 -> 0x34 */
    pack[12] = 0x34;
    pack_next_header_s_request nreq = { 0, 0, 0, 0 };
    nreq.pack = (uint64_t)pack;
    nreq.end = (uint64_t)(pack + 32);
    nreq.cursor = (uint64_t)(pack + 12);
    nreq.out = (uint64_t)&ent;
    rc = pack_next_header_s(&nreq);
    CHECK(rc == 0);
    CHECK(ent.ok == 1);
    CHECK(ent.type == 3);
    CHECK(ent.size == 4);
    CHECK(ent.cursor == (uint64_t)(pack + 13));

    pack[12] = 0x05;   /* тип 0 недопустим */
    rc = pack_next_header_s(&nreq);
    CHECK(rc == 0);
    CHECK(ent.ok == 0);

    /* расстояние OFS_DELTA: 0x05 -> 5 */
    pack[14] = 0x05;
    pack_read_ofs_s_request oreq = { 0, 0, 0, 0 };
    oreq.pack = (uint64_t)pack;
    oreq.end = (uint64_t)(pack + 32);
    oreq.cursor = (uint64_t)(pack + 14);
    oreq.out = (uint64_t)&ofs;
    rc = pack_read_ofs_s(&oreq);
    CHECK(rc == 0);
    CHECK(ofs.ok == 1);
    CHECK(ofs.distance == 5);
    CHECK(ofs.cursor == (uint64_t)(pack + 15));

    /* SHA базы REF_DELTA — 20 байт */
    pack_read_ref_delta_s_request rreq = { 0, 0, 0, 0 };
    rreq.pack = (uint64_t)pack;
    rreq.end = (uint64_t)(pack + 40);
    rreq.cursor = (uint64_t)(pack + 16);
    rreq.out = (uint64_t)&ref;
    rc = pack_read_ref_delta_s(&rreq);
    CHECK(rc == 0);
    CHECK(ref.ok == 1);
    CHECK(ref.sha == (uint64_t)(pack + 16));
    CHECK(ref.cursor == (uint64_t)(pack + 36));

    rreq.end = (uint64_t)(pack + 30);   /* до конца меньше 20 байт */
    rc = pack_read_ref_delta_s(&rreq);
    CHECK(rc == 0);
    CHECK(ref.ok == 0);

    /* битые запросы: нулевой пак */
    nreq.pack = 0;
    CHECK(pack_next_header_s(&nreq) == -1);
    oreq.pack = 0;
    CHECK(pack_read_ofs_s(&oreq) == -1);
    rreq.pack = 0;
    CHECK(pack_read_ref_delta_s(&rreq) == -1);
    hreq.pack = 0;
    CHECK(pack_read_header_s(&hreq) == -1);
}

/* --- pack_inflate_entry_s и inflate_head_s ----------------------------- */
static void test_pack_inflate(void) {
    unsigned char pack[256];
    unsigned char out[256];
    struct kernel_pack_inflate res;
    long zlen;

    zlen = deflate_fixed(sample, sizeof sample - 1, pack);
    CHECK(zlen > 0);

    pack_inflate_entry_s_request req = { 0, 0, 0, 0, 0, 0 };
    req.pack = (uint64_t)pack;
    req.bound = (uint64_t)(pack + zlen);
    req.cursor = (uint64_t)pack;
    req.buf = (uint64_t)out;
    req.cap = sizeof out;
    req.out = (uint64_t)&res;
    long rc = pack_inflate_entry_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == (long)(sizeof sample - 1));
    CHECK(res.end == (uint64_t)(pack + zlen));
    CHECK(res.inf_err == 0);
    CHECK(memcmp(out, sample, sizeof sample - 1) == 0);

    /* курсор за границей записи — -3 */
    req.cursor = (uint64_t)(pack + zlen + 10);
    memset(&res, 0xff, sizeof res);
    rc = pack_inflate_entry_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == -3);

    /* нулевой буфер — битый запрос */
    req.buf = 0;
    CHECK(pack_inflate_entry_s(&req) == -1);
}

static void test_inflate_head(void) {
    unsigned char z[256];
    unsigned char out[256];
    struct kernel_inflate_head res;
    long zlen = deflate_fixed(sample, sizeof sample - 1, z);
    CHECK(zlen > 0);

    inflate_head_s_request req = { 0, 0, 0, 0, 0 };
    req.stream = (uint64_t)z;
    req.len = (uint64_t)zlen;
    req.out = (uint64_t)out;
    req.need = sizeof out;
    req.result = (uint64_t)&res;
    memset(out, 0xee, sizeof out);
    long rc = inflate_head_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == (long)(sizeof sample - 1));
    CHECK(res.written == sizeof sample - 1);
    CHECK(res.inf_err == 0);
    CHECK(res.end == (uint64_t)(z + zlen));
    CHECK(memcmp(out, sample, sizeof sample - 1) == 0);

    /* нужно меньше, чем есть: предел доходит, code = -2, written — факт */
    memset(out, 0xee, sizeof out);
    memset(&res, 0xff, sizeof res);
    req.need = 5;
    rc = inflate_head_s(&req);
    CHECK(rc == 0);
    CHECK(res.code == -2);
    CHECK(res.inf_err == 9);
    CHECK(res.written <= 5);
    CHECK(memcmp(out, sample, res.written) == 0);

    req.result = 0;
    CHECK(inflate_head_s(&req) == -1);
}

/* --- delta_varint_s ---------------------------------------------------- */
static void test_delta_varint(void) {
    unsigned char data[16];
    struct kernel_delta_varint out;
    delta_varint_s_request req = { 0, 0, 0, 0 };

    data[0] = 0x81; data[1] = 0x02;   /* 1 + 2*128 = 257 */
    req.data = (uint64_t)data;
    req.len = 2;
    req.cursor = 0;
    req.out = (uint64_t)&out;
    long rc = delta_varint_s(&req);
    CHECK(rc == 0);
    CHECK(out.ok == 1);
    CHECK(out.value == 257);
    CHECK(out.cursor == 2);

    /* со смещением */
    req.cursor = 1;
    rc = delta_varint_s(&req);
    CHECK(rc == 0);
    CHECK(out.ok == 1);
    CHECK(out.value == 2);
    CHECK(out.cursor == 2);

    /* обрыв: продолжение за концом данных */
    req.cursor = 0;
    req.len = 1;
    rc = delta_varint_s(&req);
    CHECK(rc == 0);
    CHECK(out.ok == 0);
    CHECK(out.value == 0);
    CHECK(out.cursor == 0);

    /* переполнение 64 бит */
    memset(data, 0xff, sizeof data);
    req.len = 10;
    req.cursor = 0;
    rc = delta_varint_s(&req);
    CHECK(rc == 0);
    CHECK(out.ok == 0);
    CHECK(out.cursor == 0);

    req.data = 0;
    CHECK(delta_varint_s(&req) == -1);
}

/* --- odb_gitidx_find_s и odb_gitidx_prefix_range_s (минимальный .idx v2) */
static unsigned char gidx[1200];
static size_t gidx_len;

static void build_gitidx(void) {
    /* один ключ: aa bb cc ... */
    unsigned char key[20];
    for (int i = 0; i < 20; i++) key[i] = (unsigned char)(0xaa + i);
    memset(gidx, 0, sizeof gidx);
    gidx[0] = 0xff; gidx[1] = 0x74; gidx[2] = 0x4f; gidx[3] = 0x63;
    be32(gidx + 4, 2);
    for (int i = 0; i < 256; i++)
        be32(gidx + 8 + i * 4, (uint32_t)(i >= 0xaa ? 1 : 0));
    memcpy(gidx + 1032, key, 20);
    be32(gidx + 1052, 0);            /* CRC */
    be32(gidx + 1056, 100);          /* смещение в .pack */
    gidx_len = 1032 + 28 + 40;
}

static void test_gitidx(void) {
    unsigned char key[20];
    unsigned char other[20];
    struct kernel_gitidx_find find;
    struct kernel_gitidx_range range;
    for (int i = 0; i < 20; i++) key[i] = (unsigned char)(0xaa + i);
    for (int i = 0; i < 20; i++) other[i] = 0x40;

    odb_gitidx_find_s_request req = { 0, 0, 0, 0 };
    req.idx = (uint64_t)gidx;
    req.idx_len = gidx_len;
    req.key = (uint64_t)key;
    req.out = (uint64_t)&find;
    long rc = odb_gitidx_find_s(&req);
    CHECK(rc == 0);
    CHECK(find.found == 1);
    CHECK(find.offset == 100);
    CHECK(find.large == 0);

    req.key = (uint64_t)other;
    rc = odb_gitidx_find_s(&req);
    CHECK(rc == 0);
    CHECK(find.found == 0);

    req.idx = (uint64_t)gidx;
    req.idx_len = 100;                 /* короткий .idx — данные не годятся */
    req.key = (uint64_t)key;
    rc = odb_gitidx_find_s(&req);
    CHECK(rc == 0);
    CHECK(find.found == (uint64_t)-1);   /* поле — uint64_t */

    req.idx_len = gidx_len;
    req.key = 0;
    CHECK(odb_gitidx_find_s(&req) == -1);

    /* диапазон префикса: hex "aaab" — это первый ключ (aa ab ...) */
    odb_gitidx_prefix_range_s_request preq = { 0, 0, 0, 0, 0 };
    preq.idx = (uint64_t)gidx;
    preq.idx_len = gidx_len;
    preq.prefix = (uint64_t)"aaab";
    preq.prefix_len = 4;
    preq.out = (uint64_t)&range;
    rc = odb_gitidx_prefix_range_s(&preq);
    CHECK(rc == 0);
    CHECK(range.found == 1);
    CHECK(range.first == 0);
    CHECK(range.last == 1);
    CHECK(range.count == 1);

    preq.prefix = (uint64_t)"ffff";
    rc = odb_gitidx_prefix_range_s(&preq);
    CHECK(rc == 0);
    CHECK(range.found == 0);
    CHECK(range.count == 0);

    preq.prefix = 0;
    CHECK(odb_gitidx_prefix_range_s(&preq) == -1);
}

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    build_gitidx();

    test_idx_find();
    test_idx_hash_find();
    test_tree();
    test_ref_parse_loose();
    test_refs_next_packed();
    test_commit_parents();
    test_tag_field();
    test_ref_short_name();
    test_tag_target();
    test_resolve_deref();
    test_inflate();
    test_obj_header();
    test_pack_frames();
    test_pack_inflate();
    test_inflate_head();
    test_delta_varint();
    test_gitidx();

    printf("capi: %s, случаев: %d\n", fails ? "FAIL" : "PASS", cases);
    if (fails) printf("capi: провалов %d\n", fails);
    return fails;
}
