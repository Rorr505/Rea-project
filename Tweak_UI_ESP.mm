// ============================================================
//  KrythonZ - UI ONLY build  (ImGui + Metal overlay, iOS dylib)
//
//  All cheat / engine functions and the ACCOUNT tab were removed.
//  What is left:
//    - Metal overlay window + top pill (tap = open / close menu)
//    - Menu with one tab:  SETTINGS
//        LANGUAGE   (English / Thai)
//        MENU       (pill, hide-on-record, opacity, hide menu)
//        STATUS     (overlay / font / hook engine / display)
//        ABOUT
//
//  HOW TO ADD A NEW TAB  (copy the ESP tab as a template)
//    1. add  X(TAB_xxx, "NAME", "ชื่อไทย")  and the texts it uses to MENU_STRINGS (English + Thai)
//    2. write  inline void PageXxx(float avail)  -  copy PageEsp(), keep the BeginPanel/EndPanel pattern
//    3. in Draw(): add Tr(TAB_xxx) to  tabs[]  and raise  tabN
//    4. in Draw(): add  case N: PageXxx(avail); break;  to the switch
//  Widgets: Check (switch) / SliderRow / ComboRow (dropdown) / ActionButton / NoteText / InfoRow
//
//  Build: Theos, ARCHS = arm64 arm64e, link UIKit MetalKit Foundation,
//         needs Dear ImGui (imgui.cpp/draw/tables/widgets + imgui_impl_metal.mm).
// ============================================================
#ifndef IMGUI_DEFINE_MATH_OPERATORS
#define IMGUI_DEFINE_MATH_OPERATORS
#endif
#import <UIKit/UIKit.h>
#import <MetalKit/MetalKit.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>

#include <float.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <mach-o/dyld.h>     // EspCore.h: หา base ของโมดูลตอนรัน
#include <mach/mach.h>         // EspCore.h: vm_read_overwrite (อ่านหน่วยความจำแบบไม่ crash)
#include <mach/vm_region.h>
#include <mach-o/getsect.h>     // EspCore.h: getsegmentdata (ขนาด __TEXT)
#include <stdarg.h>
#include <string>
#include <time.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>        // EspCore.h: breadcrumb file (รอด crash)
#if __has_include(<ptrauth.h>)
#include <ptrauth.h>         // EspCore.h: arm64e - sign function pointer ก่อนเรียกเมธอดเกม
#endif

#include <atomic>
#include "imgui.h"
#include "imgui_internal.h"
#include "imgui_impl_metal.h"
extern bool g_bypassReady;
extern int  g_bypassHookCount;
extern int  g_blockedPathCount;
extern int  g_hiddenImageCount;
extern int  g_sysctlBlockCount;
extern bool g_aceIsCheatHooked;

// hide the overlay while the screen is being recorded / mirrored (screenshots still show it)
static bool gHideOnCapture = true;
// set at startup: is a hook engine (MSHookFunction) present in this process?  (status row only)
static bool gSubstrateFound = false;

// ============================================================
//  UI LAYER  (namespace ArssMenu)
// ============================================================
namespace ArssMenu {

// ---- global UI scale (70%) ----
static constexpr float kS = 0.70f;
inline float U(float x) { return x * kS; }

static const ImVec4 kAccent  = ImVec4(0.486f, 0.302f, 1.000f, 1.0f);
static const ImVec4 kAccent2 = ImVec4(0.250f, 0.620f, 0.950f, 1.0f);
static const ImVec4 kMuted   = ImVec4(0.600f, 0.600f, 0.700f, 1.0f);
static const ImVec4 kStatus  = ImVec4(0.450f, 0.700f, 1.000f, 1.0f);
static const ImVec4 kOK      = ImVec4(0.450f, 0.900f, 0.550f, 1.0f);

struct State {
    bool  open = true;
    int   tab  = 0;
    int   lang = 0;                // 0 = English, 1 = Thai
    bool  showPill = true;
    float menuAlpha = 1.0f;
};
inline State& S() { static State s; return s; }
inline bool g_thaiOK = false;      // set when a Thai-capable font was merged into the atlas

// ---------------- localisation (English / Thai) ----------------
// One table, one macro: ids and both languages stay aligned, so a missing translation cannot happen.
#define MENU_STRINGS(X) \
    X(TAB_SETTINGS, "SETTINGS", "ตั้งค่า") \
    X(P_E_PRESET,   "PRESET",   "ชุดสำเร็จรูป") \
    X(P_E_TEXT,     "TEXT",     "ข้อความ") \
    X(P_E_RANGE,    "DISTANCE", "ระยะ") \
    X(E_PRESET,     "Preset",   "ชุดสำเร็จรูป") \
    X(O_P_MIN,      "Minimal",  "เรียบง่าย") \
    X(O_P_BAL,      "Balanced", "สมดุล") \
    X(O_P_FULL,     "Full",     "ครบ") \
    X(E_HPSIDE,     "Health bar", "แถบเลือด") \
    X(O_LEFT,       "Left",     "ซ้าย") \
    X(O_RIGHT,      "Right",    "ขวา") \
    X(E_CORNER,     "Corner length", "ความยาวมุม") \
    X(E_SHADOW,     "Soft shadow", "เงานุ่ม") \
    X(E_SKELA,      "Skeleton opacity", "ความทึบโครงกระดูก") \
    X(E_TSIZE,      "Text size", "ขนาดข้อความ") \
    X(E_TBG,        "Text background", "พื้นหลังข้อความ") \
    X(E_TMAX,       "Max labels", "จำนวนป้ายสูงสุด") \
    X(E_MAXD,       "Max distance", "ระยะสูงสุด") \
    X(E_FADE,       "Fade by distance", "จางตามระยะ") \
    X(E_HIDDIM,     "Behind-wall opacity", "ความทึบหลังกำแพง") \
    X(E_RPOS,       "Radar position", "ตำแหน่งเรดาร์") \
    X(O_TL,         "Top left", "บนซ้าย") \
    X(O_TR,         "Top right", "บนขวา") \
    X(O_BL,         "Bottom left", "ล่างซ้าย") \
    X(O_BR,         "Bottom right", "ล่างขวา") \
    X(TAB_ESP,      "ESP",      "อีเอสพี") \
    X(P_E_FEAT,     "FEATURES", "ฟีเจอร์") \
    X(P_E_TRACK,    "TRACKING", "การติดตาม") \
    X(P_E_STYLE,    "STYLE",    "รูปแบบ") \
    X(P_E_RADAR,    "RADAR",    "เรดาร์") \
    X(E_NAME,       "Name",     "ชื่อ") \
    X(E_HEALTH,     "Health",   "เลือด") \
    X(E_BOX,        "Box",      "กรอบ") \
    X(E_SKELETON,   "Skeleton", "โครงกระดูก") \
    X(E_WEAPON,     "Weapons",  "อาวุธ") \
    X(E_DIST,       "Distance", "ระยะทาง") \
    X(E_LINE,       "Line",     "เส้น") \
    X(E_ARROW,      "Arrow",    "ลูกศร") \
    X(E_VIEW,       "View direction", "ทิศที่มอง") \
    X(E_WALL,       "Behind wall", "หลังกำแพง") \
    X(E_COUNT,      "Count",    "จำนวน") \
    X(E_RADAR,      "Radar",    "เรดาร์") \
    X(E_BOXSTYLE,   "Box style", "แบบกรอบ") \
    X(E_COLOR,      "Color",    "สี") \
    X(E_LINEPOS,    "Line from", "เส้นเริ่มจาก") \
    X(E_THICK,      "Thickness", "ความหนา") \
    X(E_OPACITY,    "Opacity",  "ความทึบ") \
    X(E_RSIZE,      "Radar size", "ขนาดเรดาร์") \
    X(E_RRANGE,     "Radar range", "ระยะเรดาร์") \
    X(E_RESET,      "Reset to default", "คืนค่าเริ่มต้น") \
    X(O_FULL,       "Full",     "เต็ม") \
    X(O_CORNER,     "Corner",   "มุม") \
    X(O_ROUND,      "Rounded",  "โค้งมน") \
    X(O_TOP,        "Top",      "บน") \
    X(O_CENTER,     "Center",   "กลาง") \
    X(O_BOTTOM,     "Bottom",   "ล่าง") \
    X(C_VIOLET,     "Violet",   "ม่วง") \
    X(C_CYAN,       "Cyan",     "ฟ้า") \
    X(C_MINT,       "Mint",     "เขียวมิ้นต์") \
    X(C_ROSE,       "Rose",     "ชมพู") \
    X(C_WHITE,      "White",    "ขาว") \
    X(P_LANG,       "LANGUAGE", "ภาษา") \
    X(P_MENU,       "MENU",     "เมนู") \
    X(P_STATUS,     "STATUS",   "สถานะ") \
    X(P_ABOUT,      "ABOUT",    "เกี่ยวกับ") \
    X(SL_ALPHA,     "Opacity",  "ความทึบ") \
    X(S_LANG,       "Language", "ภาษา") \
    X(S_PILL,       "Show Top Pill", "แสดงแถบด้านบน") \
    X(S_HIDEREC,    "Hide from screen recording", "ซ่อนตอนอัดหน้าจอ") \
    X(S_HIDE,       "Hide Menu", "ซ่อนเมนู") \
    X(H_THAI_MISSING, "Thai font not found - showing English. Put a Thai .ttf at Documents/ArssThai.ttf", \
                    "Thai font not found - showing English. Put a Thai .ttf at Documents/ArssThai.ttf") \
    X(ST_OVERLAY,   "Overlay", "โอเวอร์เลย์") \
    X(ST_FONT,      "Thai font", "ฟอนต์ไทย") \
    X(ST_HOOK,      "Hook engine", "ตัวฮุก") \
    X(ST_BYPASS,    "Bypass", "บายพาส") \
    X(ST_HOOKS,     "Hooks", "ฮุก") \
    X(ST_DISPLAY,   "Display", "หน้าจอ") \
    X(ST_OK,        "ready", "พร้อม") \
    X(ST_WAIT,      "waiting", "กำลังรอ") \
    X(P_DEBUG,      "DEBUG",    "ดีบัก") \
    X(DB_LOG,       "Debug log", "บันทึกดีบัก") \
    X(DB_SCREEN,    "Show debug on screen", "แสดงดีบักบนจอ") \
    X(DB_READ,      "Read game data", "อ่านข้อมูลเกม") \
    X(DB_READOFF,   "Game reading is OFF - ESP does not touch the game", "ปิดการอ่านเกมอยู่ - ESP ไม่แตะเกม") \
    X(DB_COPY,      "Copy report", "คัดลอกรายงาน") \
    X(DB_SAVE,      "Save report to file", "บันทึกรายงานเป็นไฟล์") \
    X(DB_CLEAR,     "Clear log", "ล้างบันทึก") \
    X(DB_COPIED,    "Copied to clipboard", "คัดลอกแล้ว") \
    X(DB_SAVED,     "Saved: Documents/ArssEspDebug.txt", "บันทึกแล้ว: Documents/ArssEspDebug.txt") \
    X(DB_SAVEFAIL,  "Save failed", "บันทึกไม่สำเร็จ") \
    X(DB_PREV,      "Previous run stopped at", "รอบก่อนหยุดที่") \
    X(DB_NOTE,      "If something goes wrong: Copy report, then paste it to the assistant.", "ถ้ามีอะไรผิดพลาด: กดคัดลอกรายงาน แล้ววางให้ผู้ช่วยดู") \
    X(APP_SUB,      "Rust Mobile", "Rust Mobile") \
    X(ABOUT_1,      "KrythonZ menu v1.0.0", "เมนู KrythonZ v1.0.0") \
    X(ABOUT_2,      "ImGui + Metal / iOS dylib", "ImGui + Metal / ไดลิบ iOS") \
    X(ABOUT_3,      "UI only - no cheat functions", "เฉพาะ UI - ไม่มีฟังก์ชันโกง")

enum StrId {
#define X(id, en, th) id,
    MENU_STRINGS(X)
#undef X
    STR_COUNT
};

static const char* const kText[STR_COUNT][2] = {
#define X(id, en, th) { en, th },
    MENU_STRINGS(X)
#undef X
};

// ---------------- Thai mark fix ----------------
// ImGui does no text shaping: Thai vowels/tone marks that sit above or below a consonant are drawn as ordinary
// glyphs that advance the cursor, so they "float" to the right of the letter (and tone marks never stack above a vowel).
// Fix: after the atlas is built we add shifted copies of every combining mark (zero advance, centred on the previous
// consonant; raised / moved left / lowered variants) at private-use code points, and ThaiShape() rewrites each Thai
// string to use them. Only ImGui < 1.92 (legacy atlas); on newer versions the text is left unchanged.
inline bool g_thaiShapeOK = false;
static constexpr unsigned kThaiPuaBase = 0xE800;       // + (mark - 0x0E30) * 4 + variant   (0 plain, 1 raised, 2 left, 3 lowered)

inline bool IsThaiMark(unsigned c) { return c == 0x0E31 || (c >= 0x0E34 && c <= 0x0E3A) || (c >= 0x0E47 && c <= 0x0E4E); }

inline std::string ThaiShape(const char* in) {
    std::string out;
    if (!in) return out;
    unsigned base = 0, prevMark = 0;
    for (const unsigned char* p = (const unsigned char*)in; *p; ) {
        unsigned c; int n;
        if (*p < 0x80)                 { c = *p;                                                              n = 1; }
        else if ((*p & 0xE0) == 0xC0)  { c = ((*p & 0x1F) << 6)  | (p[1] & 0x3F);                            n = 2; }
        else if ((*p & 0xF0) == 0xE0)  { c = ((*p & 0x0F) << 12) | ((p[1] & 0x3F) << 6) | (p[2] & 0x3F);   n = 3; }
        else                           { out.append((const char*)p, 4); p += 4; base = prevMark = 0; continue; }
        if (!g_thaiShapeOK || !IsThaiMark(c)) {
            out.append((const char*)p, n); p += n;
            if (!IsThaiMark(c)) { base = c; prevMark = 0; }
            continue;
        }
        p += n;
        int v = 0;
        const bool tone  = (c >= 0x0E48 && c <= 0x0E4C);
        const bool upper = (c == 0x0E31 || (c >= 0x0E34 && c <= 0x0E37) || c == 0x0E47 || c == 0x0E4D);
        if (tone) {
            bool afterUpper = (prevMark == 0x0E31 || (prevMark >= 0x0E34 && prevMark <= 0x0E37) || prevMark == 0x0E47 || prevMark == 0x0E4D);
            if (afterUpper) v = 1;                                                                     // tone mark above an upper vowel
            else if (base == 0x0E1B || base == 0x0E1D || base == 0x0E1F || base == 0x0E2C) v = 2;      // tall consonant (ป ฝ ฟ ฬ): move left
        } else if (!upper && (base == 0x0E0D || base == 0x0E10)) v = 3;                                // lower vowel under ญ ฐ: move down
        unsigned pua = kThaiPuaBase + (c - 0x0E30) * 4 + v;
        out += (char)(0xE0 | (pua >> 12));
        out += (char)(0x80 | ((pua >> 6) & 0x3F));
        out += (char)(0x80 | (pua & 0x3F));
        prevMark = c;
    }
    return out;
}

#if defined(IMGUI_VERSION_NUM) && IMGUI_VERSION_NUM < 19200
inline bool BuildThaiMarks(ImFont* f) {
    if (!f) return false;
    const ImFontGlyph* gk = f->FindGlyphNoFallback((ImWchar)0x0E01);
    if (!gk) return false;
    const float A = gk->AdvanceX;
    const ImFontGlyph* gv = f->FindGlyphNoFallback((ImWchar)0x0E34);
    const float vh = gv ? (gv->Y1 - gv->Y0) : A * 0.4f;
    bool any = false;
    for (unsigned m = 0x0E30; m <= 0x0E4F; m++) {
        if (!IsThaiMark(m)) continue;
        const ImFontGlyph* g = f->FindGlyphNoFallback((ImWchar)m);
        if (!g) continue;
        const ImFontGlyph src = *g;                                   // copy: AddGlyph may reallocate the glyph array
        const float w = src.X1 - src.X0, x0 = -(A + w) * 0.5f;        // centred over the previous consonant
        for (int v = 0; v < 4; v++) {
            float dx = 0.f, dy = 0.f;
            if (v == 1) dy = -vh * 0.95f;
            if (v == 2) dx = -A * 0.28f;
            if (v == 3) dy = A * 0.30f;
            f->AddGlyph(nullptr, (ImWchar)(kThaiPuaBase + (m - 0x0E30) * 4 + v),
                        x0 + dx, src.Y0 + dy, x0 + dx + w, src.Y1 + dy, src.U0, src.V0, src.U1, src.V1, 0.0f);
            any = true;
        }
    }
    if (any) f->BuildLookupTable();
    return any;
}
#endif

// text in the current language (falls back to English when no Thai font was found)
inline const char* Tr(StrId id) {
    int l = (S().lang == 1 && g_thaiOK) ? 1 : 0;
    if (l == 1 && g_thaiShapeOK) {
        static std::string cache[STR_COUNT];
        static bool done[STR_COUNT] = {};
        if (!done[id]) { cache[id] = ThaiShape(kText[id][1]); done[id] = true; }
        return cache[id].c_str();
    }
    return kText[id][l];
}

#define MENU_LANG_KEY @"ArssMenuLang2"
inline void SaveLang() {
    [[NSUserDefaults standardUserDefaults] setInteger:S().lang forKey:MENU_LANG_KEY];
}
inline void LoadLang() {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:MENU_LANG_KEY]) { S().lang = (int)[d integerForKey:MENU_LANG_KEY]; return; }
    S().lang = 0;                                                  // first launch: English (switch to Thai from the EN/TH button or Settings)
}

inline float g_safeTop = 0.f;
inline ImTextureID g_logo = (ImTextureID)0;   // KZ logo (loaded in ArssView init)
inline bool g_fast = true;                    // true while anything animates (60fps)

// ---------------- animation helpers ----------------
inline float EaseOut(float t) { t = ImClamp(t, 0.f, 1.f); float u = 1.f - t; return 1.f - u * u * u; }
inline float EaseBack(float t) {
    t = ImClamp(t, 0.f, 1.f);
    const float c1 = 1.1f, c3 = c1 + 1.f;
    float x = t - 1.f;
    return 1.f + c3 * x * x * x + c1 * x * x;
}
// raw color with the current style alpha applied (for custom draw-list drawing)
inline ImU32 Al(ImU32 c) {
    float a = ImGui::GetStyle().Alpha;
    ImU32 aa = (ImU32)((float)((c >> 24) & 0xFF) * a);
    return (c & 0x00FFFFFFu) | (aa << 24);
}
// smooth value that chases `target` (stored per widget id)
inline float Anim(ImGuiID id, float target, float speed) {
    ImGuiStorage* st = ImGui::GetStateStorage();
    float cur = st->GetFloat(id, target);
    float dt = ImGui::GetIO().DeltaTime;
    cur += (target - cur) * (1.f - expf(-speed * dt));
    st->SetFloat(id, cur);
    return cur;
}

// ---------------- touch scrolling (drag anywhere, inertia, zero-frame latency) ----------------
struct ScrollState {
    float scroll = 0.f, maxY = 0.f, vel = 0.f, scrollAtClick = 0.f, bar = 0.f;
    bool  armed = false, dragging = false;
};
inline ScrollState g_scrContent;
inline bool g_scrolling = false;        // a touch-scroll gesture is in progress
inline bool g_sliderLock = false;       // a slider is being dragged horizontally
inline bool g_sliderLockPrev = false;
static constexpr float kDragThr = 4.f;  // points before a touch becomes a gesture

// call BEFORE BeginChild, with the child's screen rect
inline void TouchScrollUpdate(ScrollState& st, ImVec2 rmin, ImVec2 rmax) {
    ImGuiIO& io = ImGui::GetIO();
    float dt = io.DeltaTime;
    bool inside = io.MousePos.x >= rmin.x && io.MousePos.x <= rmax.x &&
                  io.MousePos.y >= rmin.y && io.MousePos.y <= rmax.y;
    if (ImGui::IsMouseClicked(0) && inside &&
        !ImGui::IsPopupOpen("", ImGuiPopupFlags_AnyPopupId | ImGuiPopupFlags_AnyPopupLevel)) {
        st.armed = true; st.dragging = false; st.vel = 0.f; st.scrollAtClick = st.scroll;
    }
    if (st.armed) {
        if (io.MouseDown[0]) {
            ImVec2 d = io.MousePos - io.MouseClickedPos[0];
            if (!st.dragging && !g_sliderLockPrev && fabsf(d.y) > kDragThr && fabsf(d.y) >= fabsf(d.x)) {
                st.dragging = true; g_scrolling = true;
            }
            if (st.dragging) {
                float target = ImClamp(st.scrollAtClick - d.y, 0.f, st.maxY);
                float v = (target - st.scroll) / dt;
                st.vel = ImLerp(st.vel, ImClamp(v, -3000.f, 3000.f), 0.5f);
                st.scroll = target;
            }
        } else {
            st.armed = false; st.dragging = false; g_scrolling = false;
        }
    } else if (fabsf(st.vel) > 6.f) {      // inertia after release
        st.scroll = ImClamp(st.scroll + st.vel * dt, 0.f, st.maxY);
        if (st.scroll <= 0.f || st.scroll >= st.maxY) st.vel = 0.f;
        st.vel *= expf(-3.2f * dt);
    } else {
        st.vel = 0.f;
    }
    ImGui::SetNextWindowScroll(ImVec2(0.f, st.scroll));
}
// call right AFTER BeginChild
inline void TouchScrollBegin(ScrollState& st) {
    st.maxY = ImGui::GetScrollMaxY();
    st.scroll = ImClamp(ImGui::GetScrollY(), 0.f, ImMax(st.maxY, 0.f));
    if (st.dragging) ImGui::ClearActiveID();   // cancel taps on widgets under the finger
}

// thin auto-hiding scroll indicator (visual only)
inline void ScrollIndicator(ScrollState& st) {
    float dt = ImGui::GetIO().DeltaTime;
    float maxY = ImGui::GetScrollMaxY();
    bool act = (st.armed && st.dragging) || fabsf(st.vel) > 6.f;
    st.bar += ((act ? 1.f : 0.f) - st.bar) * (1.f - expf(-(act ? 20.f : 2.2f) * dt));
    if (maxY < 1.f || st.bar < 0.01f) return;
    ImVec2 wp = ImGui::GetWindowPos(), ws = ImGui::GetWindowSize();
    float bh = ImMax(U(24), ws.y * ws.y / (ws.y + maxY));
    float by = wp.y + (ImGui::GetScrollY() / maxY) * (ws.y - bh);
    float x1 = wp.x + ws.x - U(2), x0 = x1 - U(3);
    ImGui::GetWindowDrawList()->AddRectFilled(ImVec2(x0, by), ImVec2(x1, by + bh),
        Al(IM_COL32(150, 110, 255, (int)(170.f * st.bar))), U(2));
}

// ---------------- style ----------------
inline void ApplyStyle() {
    ImGuiStyle& s = ImGui::GetStyle();
    s.WindowRounding = 16.f;  s.ChildRounding = 12.f;  s.FrameRounding = 7.f;
    s.PopupRounding  = 10.f;  s.GrabRounding  = 9.f;   s.ScrollbarRounding = 8.f;
    s.WindowBorderSize = 1.f; s.ChildBorderSize = 1.f; s.FrameBorderSize = 0.f; s.PopupBorderSize = 1.f;
    s.WindowPadding = ImVec2(12, 10);  s.FramePadding = ImVec2(7, 5);
    s.ItemSpacing = ImVec2(10, 9);     s.ItemInnerSpacing = ImVec2(8, 6);
    s.ScrollbarSize = 4.f;             s.GrabMinSize = 14.f;

    ImVec4* c = s.Colors;
    c[ImGuiCol_Text]             = ImVec4(0.93f, 0.93f, 0.97f, 1.f);
    c[ImGuiCol_TextDisabled]     = kMuted;
    c[ImGuiCol_WindowBg]         = ImVec4(0.050f, 0.050f, 0.082f, 0.98f);
    c[ImGuiCol_ChildBg]          = ImVec4(0.075f, 0.075f, 0.115f, 1.00f);
    c[ImGuiCol_PopupBg]          = ImVec4(0.070f, 0.070f, 0.110f, 0.98f);
    c[ImGuiCol_Border]           = ImVec4(0.50f, 0.40f, 1.00f, 0.20f);
    c[ImGuiCol_FrameBg]          = ImVec4(0.115f, 0.105f, 0.185f, 1.f);
    c[ImGuiCol_FrameBgHovered]   = ImVec4(0.150f, 0.130f, 0.250f, 1.f);
    c[ImGuiCol_FrameBgActive]    = ImVec4(0.180f, 0.150f, 0.300f, 1.f);
    c[ImGuiCol_CheckMark]        = ImVec4(0.640f, 0.470f, 1.000f, 1.f);
    c[ImGuiCol_SliderGrab]       = kAccent;
    c[ImGuiCol_SliderGrabActive] = ImVec4(0.700f, 0.520f, 1.000f, 1.f);
    c[ImGuiCol_Button]           = ImVec4(0.115f, 0.105f, 0.185f, 1.f);
    c[ImGuiCol_ButtonHovered]    = ImVec4(0.220f, 0.170f, 0.380f, 1.f);
    c[ImGuiCol_ButtonActive]     = kAccent;
    c[ImGuiCol_Header]           = ImVec4(0.300f, 0.200f, 0.600f, 0.55f);
    c[ImGuiCol_HeaderHovered]    = ImVec4(0.350f, 0.240f, 0.700f, 0.70f);
    c[ImGuiCol_HeaderActive]     = ImVec4(0.400f, 0.280f, 0.800f, 0.85f);
    c[ImGuiCol_ScrollbarBg]      = ImVec4(0, 0, 0, 0);
    c[ImGuiCol_ScrollbarGrab]    = ImVec4(0.486f, 0.302f, 1.f, 0.55f);
    c[ImGuiCol_Separator]        = ImVec4(1, 1, 1, 0.07f);

    s.ScaleAllSizes(kS);   // -> 70% of every padding / rounding / spacing
}

// ---------------- widgets ----------------
// animated checkbox (tap on release, so dragging to scroll never toggles)
inline bool Check(const char* label, bool* v) {
    ImGui::PushID(label);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    float w = ImGui::GetContentRegionAvail().x;
    float h = ImGui::GetFrameHeight();
    float bx = U(18.f);
    bool changed = false;
    if (ImGui::InvisibleButton("##c", ImVec2(w, h))) { *v = !*v; changed = true; }
    ImGuiID gid = ImGui::GetItemID();
    float t  = Anim(gid ^ 0xA11u, *v ? 1.f : 0.f, 16.f);
    float pr = Anim(gid ^ 0xB22u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);

    ImVec2 b0(p.x, p.y + (h - bx) * 0.5f), b1(b0.x + bx, b0.y + bx);
    ImVec4 offc = ImLerp(ImVec4(0.115f, 0.105f, 0.185f, 1.f), ImVec4(0.18f, 0.15f, 0.30f, 1.f), pr);
    dl->AddRectFilled(b0, b1, ImGui::GetColorU32(ImLerp(offc, kAccent, t)), U(6.f));
    dl->AddRect(b0, b1, Al(IM_COL32(124, 77, 255, (int)(70.f + 100.f * t))), U(6.f), 0, 1.f);
    if (t > 0.05f) {   // check mark draws in
        float cx = b0.x + bx * 0.5f, cy = b0.y + bx * 0.5f;
        ImVec2 a(cx - bx * 0.24f, cy + bx * 0.02f);
        ImVec2 m(cx - bx * 0.06f, cy + bx * 0.20f);
        ImVec2 e(cx + bx * 0.26f, cy - bx * 0.18f);
        ImVec2 pts[3] = { a, m, ImLerp(m, e, ImClamp(t, 0.f, 1.f)) };
        dl->AddPolyline(pts, 3, Al(IM_COL32(255, 255, 255, (int)(255.f * t))), ImDrawFlags_None, U(2.2f));
    }
    ImVec4 tc = ImLerp(ImVec4(0.72f, 0.72f, 0.82f, 1.f), ImVec4(0.96f, 0.96f, 1.f, 1.f), t);
    dl->AddText(ImVec2(b1.x + U(9.f), p.y + (h - ImGui::GetTextLineHeight()) * 0.5f), ImGui::GetColorU32(tc), label);
    ImGui::PopID();
    return changed;
}

// slider: horizontal drag changes the value, vertical drag scrolls the page
struct SliderDrag { ImGuiID id = 0; int mode = 0; };   // mode 0 undecided / 1 slide / 2 scroll
inline SliderDrag g_sd;

inline bool SliderRow(const char* label, float* v, float mn, float mx, const char* fmt) {
    ImGui::PushID(label);
    ImGuiIO& io = ImGui::GetIO();
    ImDrawList* dl = ImGui::GetWindowDrawList();
    float w = ImGui::GetContentRegionAvail().x * 0.52f;
    float h = ImGui::GetFrameHeight();
    ImVec2 p = ImGui::GetCursorScreenPos();
    ImGuiID id = ImGui::GetID("##s");
    ImGui::InvisibleButton("##s", ImVec2(w, h));
    bool active = ImGui::IsItemActive();
    bool changed = false;
    const float gw = U(8.f);                       // grab width
    auto setFromX = [&](float x) {
        float t = ImClamp((x - p.x - gw * 0.5f) / (w - gw), 0.f, 1.f);
        float nv = mn + (mx - mn) * t;
        if (nv != *v) { *v = nv; changed = true; }
    };
    if (ImGui::IsItemActivated()) { g_sd.id = id; g_sd.mode = 0; }
    if (active && g_sd.id == id) {
        if (g_sd.mode == 0) {
            ImVec2 d = io.MousePos - io.MouseClickedPos[0];
            if (fabsf(d.x) > kDragThr || fabsf(d.y) > kDragThr)
                g_sd.mode = (fabsf(d.x) > fabsf(d.y)) ? 1 : 2;
        }
        if (g_sd.mode == 1) { setFromX(io.MousePos.x); g_sliderLock = true; }
    }
    if (ImGui::IsItemDeactivated() && g_sd.id == id && g_sd.mode == 0 && !g_scrolling)
        setFromX(io.MouseClickedPos[0].x);         // plain tap = jump to that spot

    float t  = ImClamp((*v - mn) / (mx - mn), 0.f, 1.f);
    float st = Anim(id ^ 0xD44u, t, 28.f);         // smooth fill
    float pr = Anim(id ^ 0xE55u, (active && g_sd.mode == 1) ? 1.f : 0.f, 20.f);
    float gx = p.x + gw * 0.5f + (w - gw) * st;
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h),
        ImGui::GetColorU32(ImLerp(ImVec4(0.115f, 0.105f, 0.185f, 1.f), ImVec4(0.15f, 0.13f, 0.25f, 1.f), pr)), U(7.f));
    ImU32 c1 = ImGui::GetColorU32(ImVec4(0.38f, 0.24f, 0.80f, 1.f)), c2 = ImGui::GetColorU32(kAccent);
    float fx = ImMax(gx, p.x + U(8.f));
    dl->AddRectFilled(p, ImVec2(fx, p.y + h), c1, U(7.f));
    dl->AddRectFilledMultiColor(ImVec2(p.x + U(7.f), p.y), ImVec2(fx - U(1.f), p.y + h), c1, c2, c2, c1);
    float gh = h - U(6.f) + pr * U(2.f);
    dl->AddRectFilled(ImVec2(gx - gw * 0.5f, p.y + h * 0.5f - gh * 0.5f), ImVec2(gx + gw * 0.5f, p.y + h * 0.5f + gh * 0.5f),
                      Al(IM_COL32(255, 255, 255, 245)), U(4.f));
    char buf[48]; snprintf(buf, sizeof(buf), fmt, *v);
    ImVec2 ts = ImGui::CalcTextSize(buf);
    float tx = p.x + (w - ts.x) * 0.5f;
    dl->AddText(ImVec2(tx + 1.f, p.y + (h - ts.y) * 0.5f + 1.f), Al(IM_COL32(0, 0, 0, 120)), buf);
    dl->AddText(ImVec2(tx, p.y + (h - ts.y) * 0.5f), ImGui::GetColorU32(ImGuiCol_Text), buf);

    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);
    ImGui::PopID();
    return changed;
}

// dropdown: opens on tap (release), so scrolling over it never opens it
inline bool ComboRow(const char* label, int* cur, const char* const* items, int n, float frac = 0.52f) {
    ImGui::PushID(label);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    float w = ImGui::GetContentRegionAvail().x * frac;
    float h = ImGui::GetFrameHeight();
    ImVec2 p = ImGui::GetCursorScreenPos();
    bool tap = ImGui::InvisibleButton("##c", ImVec2(w, h));
    ImGuiID gid = ImGui::GetItemID();
    float pr = Anim(gid ^ 0xB22u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h),
        ImGui::GetColorU32(ImLerp(ImVec4(0.115f, 0.105f, 0.185f, 1.f), ImVec4(0.18f, 0.15f, 0.30f, 1.f), pr)), U(7.f));
    dl->AddText(ImVec2(p.x + U(8.f), p.y + (h - ImGui::GetTextLineHeight()) * 0.5f),
                ImGui::GetColorU32(ImGuiCol_Text), items[*cur]);
    float cx = p.x + w - U(12.f), cy = p.y + h * 0.5f, a = U(3.5f);
    dl->AddTriangleFilled(ImVec2(cx - a, cy - a * 0.5f), ImVec2(cx + a, cy - a * 0.5f), ImVec2(cx, cy + a * 0.7f),
                          Al(IM_COL32(170, 140, 255, 255)));
    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);

    bool ch = false;
    if (tap) ImGui::OpenPopup("##pop");
    ImGui::SetNextWindowPos(ImVec2(p.x, p.y + h + U(3.f)));
    ImGui::SetNextWindowSize(ImVec2(w, 0.f));
    if (ImGui::BeginPopup("##pop")) {
        for (int i = 0; i < n; i++)
            if (ImGui::Selectable(items[i], i == *cur)) { *cur = i; ch = true; }
        ImGui::EndPopup();
    }
    ImGui::PopID();
    return ch;
}

inline bool ActionButton(const char* label, ImVec2 size) {
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    bool r = ImGui::InvisibleButton(label, size);
    ImVec2 sz = ImGui::GetItemRectSize();
    float pr = Anim(ImGui::GetItemID() ^ 0xC33u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);
    dl->AddRectFilled(p, p + sz, ImGui::GetColorU32(ImLerp(ImVec4(0.115f, 0.105f, 0.185f, 1.f), kAccent, pr)), U(9.f));
    dl->AddRect(p, p + sz, Al(IM_COL32(124, 77, 255, (int)(80.f + 110.f * pr))), U(9.f), 0, 1.f);
    ImVec2 ts = ImGui::CalcTextSize(label);
    dl->AddText(ImVec2(p.x + (sz.x - ts.x) * 0.5f, p.y + (sz.y - ts.y) * 0.5f), Al(IM_COL32(245, 245, 255, 255)), label);
    return r;
}

// tab: the sliding highlight is drawn by Draw(); this handles text + press feedback
inline bool TabButton(const char* label, bool sel, ImVec2 size) {
    ImGui::PushID(label);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    bool r = ImGui::InvisibleButton("##t", size);
    ImVec2 sz = ImGui::GetItemRectSize();
    ImGuiID gid = ImGui::GetItemID();
    float st = Anim(gid ^ 0xA11u, sel ? 1.f : 0.f, 14.f);
    float pr = Anim(gid ^ 0xB22u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);
    if (pr > 0.01f)
        dl->AddRectFilled(p, p + sz, Al(IM_COL32(255, 255, 255, (int)(26.f * pr))), U(10.f));
    ImVec4 tc = ImLerp(ImVec4(0.72f, 0.72f, 0.82f, 1.f), ImVec4(1, 1, 1, 1), st);
    ImVec2 ts = ImGui::CalcTextSize(label);
    dl->AddText(ImVec2(p.x + (sz.x - ts.x) * 0.5f, p.y + (sz.y - ts.y) * 0.5f), ImGui::GetColorU32(tc), label);
    ImGui::PopID();
    return r;
}

// panels fade/slide in one after another when a tab opens
inline float g_tabT = 1.f;
inline int   g_panelIdx = 0;
inline float g_curOff = 0.f;

inline void BeginPanel(const char* title, float width) {
    float t = EaseOut(ImClamp(g_tabT * 1.8f - (float)g_panelIdx * 0.30f, 0.f, 1.f));
    g_panelIdx++;
    g_curOff = (1.f - t) * U(14.f);
    ImGui::PushStyleVar(ImGuiStyleVar_Alpha, ImGui::GetStyle().Alpha * ImMax(t, 0.02f));
    if (g_curOff > 0.f) ImGui::SetCursorPosY(ImGui::GetCursorPosY() + g_curOff);
    ImGui::BeginChild(title, ImVec2(width, 0),
        ImGuiChildFlags_Borders | ImGuiChildFlags_AlwaysUseWindowPadding | ImGuiChildFlags_AutoResizeY,
        ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetWindowPos();
    float w = ImGui::GetWindowSize().x;
    ImU32 c1 = ImGui::GetColorU32(kAccent), c2 = ImGui::GetColorU32(kAccent2);
    dl->AddRectFilledMultiColor(ImVec2(p.x + U(14.f), p.y), ImVec2(p.x + w - U(14.f), p.y + fmaxf(1.5f, U(2.f))), c1, c2, c2, c1);
    ImGui::SetWindowFontScale(0.80f);
    ImGui::TextColored(ImVec4(0.88f, 0.88f, 0.96f, 1), "%s", title);
    ImGui::SetWindowFontScale(1.0f);
    ImGui::Spacing();
}
inline void EndPanel() {
    ImGui::EndChild();
    ImGui::PopStyleVar();
    if (g_curOff > 0.f) ImGui::SetCursorPosY(ImGui::GetCursorPosY() - g_curOff);
}

// ---------------- small helpers ----------------
template <typename L, typename R>
inline void TwoCols(float avail, L left, R right) {
    if (avail >= U(470.f)) {
        float gap = U(12.f);
        float cw = floorf((avail - gap) * 0.5f);
        ImGui::BeginGroup(); left(cw);  ImGui::EndGroup();
        ImGui::SameLine(0, gap);
        ImGui::BeginGroup(); right(cw); ImGui::EndGroup();
    } else { left(avail); right(avail); }
}

inline void NoteText(const char* t) {
    ImGui::PushTextWrapPos(0.f);
    ImGui::TextColored(kMuted, "%s", t);
    ImGui::PopTextWrapPos();
}

// "label ........ value"  (value right-aligned, colored)
inline void InfoRow(const char* label, const char* value, ImVec4 col) {
    ImGui::TextColored(kMuted, "%s", label);
    float vw = ImGui::CalcTextSize(value).x;
    ImGui::SameLine(ImGui::GetWindowContentRegionMax().x - vw);
    ImGui::TextColored(col, "%s", value);
}
inline void StatusLine(const char* label, bool ok) {
    InfoRow(label, ok ? Tr(ST_OK) : Tr(ST_WAIT), ok ? kOK : kStatus);
}

// ---------------- ESP tab (settings page + overlay renderer + game-data slots) ----------------
#include "EspCore.h"

// ---------------- SETTINGS page ----------------
//   left column :  LANGUAGE, MENU
//   right column:  STATUS,   ABOUT
inline void PageSettings(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel(Tr(P_LANG), w);
            const char* items[2] = { "English", g_thaiOK ? "ไทย" : "Thai (no font)" };
            if (ComboRow(Tr(S_LANG), &s.lang, items, 2)) SaveLang();
            if (!g_thaiOK) NoteText(kText[H_THAI_MISSING][0]);
            EndPanel();

            BeginPanel(Tr(P_MENU), w);
            Check(Tr(S_PILL), &s.showPill);
            Check(Tr(S_HIDEREC), &gHideOnCapture);
            SliderRow(Tr(SL_ALPHA), &s.menuAlpha, 0.4f, 1.f, "%.2f");
            if (ActionButton(Tr(S_HIDE), ImVec2(-1, U(34.f)))) s.open = false;
            EndPanel();
        },
        [&](float w) {
            ImGuiIO& io = ImGui::GetIO();
            BeginPanel(Tr(P_STATUS), w);

StatusLine(Tr(ST_OVERLAY), true);
StatusLine(Tr(ST_FONT), g_thaiOK);
StatusLine(Tr(ST_HOOK), gSubstrateFound);

// ===== Bypass real status =====
if (g_bypassReady) {
    InfoRow("Bypass", "Installed", ImVec4(0.30f, 0.95f, 0.45f, 1.f));
} else {
    InfoRow("Bypass", "Not ready", ImVec4(0.95f, 0.35f, 0.35f, 1.f));
}

char hbuf[32];
snprintf(hbuf, sizeof(hbuf), "%d hooks", g_bypassHookCount);
InfoRow("Hooks", hbuf, ImVec4(0.85f, 0.85f, 0.90f, 1.f));

// ตัวนับจริง
char bbuf[48];
snprintf(bbuf, sizeof(bbuf), "%d blocked", g_blockedPathCount);
InfoRow("Path block", bbuf, g_blockedPathCount > 0 ?
        ImVec4(0.30f, 0.95f, 0.45f, 1.f) : ImVec4(0.70f, 0.70f, 0.75f, 1.f));

snprintf(bbuf, sizeof(bbuf), "%d hidden", g_hiddenImageCount);
InfoRow("Image hide", bbuf, g_hiddenImageCount > 0 ?
        ImVec4(0.30f, 0.95f, 0.45f, 1.f) : ImVec4(0.70f, 0.70f, 0.75f, 1.f));

snprintf(bbuf, sizeof(bbuf), "%d blocked", g_sysctlBlockCount);
InfoRow("Sysctl", bbuf, g_sysctlBlockCount > 0 ?
        ImVec4(0.30f, 0.95f, 0.45f, 1.f) : ImVec4(0.70f, 0.70f, 0.75f, 1.f));

if (g_aceIsCheatHooked) {
    InfoRow("ACE ischeat", "Found", ImVec4(0.30f, 0.95f, 0.45f, 1.f));
} else {
    InfoRow("ACE ischeat", "Not found", ImVec4(0.95f, 0.70f, 0.20f, 1.f));
}

char buf[48];
snprintf(buf, sizeof(buf), "%.0f x %.0f  @%.0fx", io.DisplaySize.x, io.DisplaySize.y, io.DisplayFramebufferScale.x);
InfoRow(Tr(ST_DISPLAY), buf, ImVec4(0.93f, 0.93f, 0.97f, 1.f));

EndPanel();

            PageDebugPanel(w);

            BeginPanel(Tr(P_ABOUT), w);
            ImGui::TextColored(ImVec4(0.93f, 0.93f, 0.97f, 1.f), "%s", Tr(ABOUT_1));
            ImGui::TextColored(kMuted, "%s", Tr(ABOUT_2));
            ImGui::TextColored(kMuted, "%s", Tr(ABOUT_3));
            EndPanel();
        });
}

// ---------------- top-center pill: [logo] . MENU  (tap = open/close menu) ----------------
inline float DrawPill() {   // returns bottom y of pill
    State& s = S();
    ImGuiIO& io = ImGui::GetIO();
    if (!s.showPill) return 0.f;

    const char* label = Tr(P_MENU);
    ImFont* font = ImGui::GetFont();
    float fs = ImGui::GetFontSize();
    const float cs = 1.15f;
    ImVec2 tsz = ImGui::CalcTextSize(label);
    float tw = tsz.x * cs, th = tsz.y * cs;

    const float h = U(46.f), av = U(32.f), pad = U(8.f), gap = U(18.f), dotW = U(6.f), dotG = U(10.f);
    float w = pad + av + gap + dotW + dotG + tw + gap;
    float y = g_safeTop + U(6.f);

    ImGui::SetNextWindowPos(ImVec2(io.DisplaySize.x * 0.5f, y), ImGuiCond_Always, ImVec2(0.5f, 0.f));
    ImGui::SetNextWindowSize(ImVec2(w, h));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0, 0));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0.f);
    ImGui::Begin("##pill", nullptr,
        ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoMove |
        ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoBackground | ImGuiWindowFlags_NoSavedSettings |
        ImGuiWindowFlags_NoNav | ImGuiWindowFlags_NoFocusOnAppearing | ImGuiWindowFlags_NoBringToFrontOnFocus);
    ImVec2 p = ImGui::GetWindowPos();
    ImDrawList* dl = ImGui::GetWindowDrawList();

    if (ImGui::InvisibleButton("##pillbtn", ImVec2(w, h))) s.open = !s.open;
    bool pressed = ImGui::IsItemActive();
    float pr = Anim(ImGui::GetID("pr"), pressed ? 1.f : 0.f, 22.f);
    float po = Anim(ImGui::GetID("po"), s.open ? 1.f : 0.f, 9.f);
    float breath = 0.5f + 0.5f * sinf((float)ImGui::GetTime() * 2.4f);

    ImU32 acc = ImGui::GetColorU32(kAccent);
    ImVec4 body = ImLerp(ImVec4(0.043f, 0.039f, 0.086f, 0.93f), ImVec4(0.102f, 0.078f, 0.188f, 0.95f), pr);
    float inset = U(1.5f) * pr;     // pill squeezes slightly when pressed
    ImVec2 q0(p.x + inset, p.y + inset), q1(p.x + w - inset, p.y + h - inset);
    dl->AddRectFilled(q0, q1, ImGui::GetColorU32(body), h * 0.5f);
    if (po > 0.01f) {               // soft pulsing glow while menu is open
        dl->AddRect(ImVec2(q0.x - U(1.f), q0.y - U(1.f)), ImVec2(q1.x + U(1.f), q1.y + U(1.f)),
                    IM_COL32(124, 77, 255, (int)((40.f + 50.f * breath) * po)), h * 0.5f, 0, U(5.f));
        dl->AddRect(ImVec2(q0.x - U(1.f), q0.y - U(1.f)), ImVec2(q1.x + U(1.f), q1.y + U(1.f)),
                    IM_COL32(124, 77, 255, (int)(70.f * po)), h * 0.5f, 0, U(3.f));
    }
    dl->AddRect(q0, q1, ImGui::GetColorU32(ImLerp(ImVec4(0.486f, 0.302f, 1.f, 0.59f), kAccent, po)),
                h * 0.5f, 0, fmaxf(1.f, U(1.5f)));

    float cy = p.y + h * 0.5f;
    float x = p.x + pad;

    // avatar (KZ logo, rounded square)
    float avs = av * (1.f + 0.06f * pr);
    ImVec2 a0(x, cy - avs * 0.5f), a1(x + avs, cy + avs * 0.5f);
    dl->AddRectFilled(a0, a1, IM_COL32(8, 6, 16, 255), U(10.f));
    if (g_logo) {
        dl->AddImageRounded(g_logo, a0, a1, ImVec2(0, 0), ImVec2(1, 1), IM_COL32_WHITE, U(10.f));
    } else {
        ImVec2 lc(x + av * 0.5f, cy);
        dl->AddTriangleFilled(ImVec2(lc.x, lc.y - U(10.f)), ImVec2(lc.x - U(9.f), lc.y + U(8.f)), ImVec2(lc.x + U(9.f), lc.y + U(8.f)), acc);
    }
    dl->AddRect(a0, a1, IM_COL32(124, 77, 255, 140), U(10.f), 0, fmaxf(1.f, U(1.2f)));
    x += av + gap;

    // . MENU   (dot is green-ish while the menu is open)
    ImU32 dotCol = (po > 0.5f) ? IM_COL32(115, 230, 140, 255) : IM_COL32(150, 110, 255, 255);
    dl->AddCircleFilled(ImVec2(x + dotW * 0.5f, cy), U(2.6f), dotCol, 12);
    x += dotW + dotG;
    dl->AddText(font, fs * cs, ImVec2(x, cy - th * 0.5f), IM_COL32(244, 244, 252, 255), label);

    ImGui::End();
    ImGui::PopStyleVar(2);
    return y + h;
}

// ---------------- main menu ----------------
inline float  g_openT = 0.f;            // 0 = closed, 1 = open (animated)
inline ImVec2 g_pos = ImVec2(0, 0);
inline bool   g_posInit = false;
inline int    g_lastTab = -1;
inline bool   g_resetScroll = false;
inline float  g_indIdx = 0.f;           // sliding tab highlight (in tab units)
inline bool   g_indInit = false;
inline bool   g_dragging = false;
inline ImVec2 g_dragOff = ImVec2(0, 0);
inline ImVec2 g_lastDrawPos = ImVec2(0, 0);
inline float  g_lastMw = 0.f;

inline void Draw() {
    ImGuiIO& io = ImGui::GetIO();
    State& s = S();
    float dt = io.DeltaTime;

    g_sliderLockPrev = g_sliderLock;
    g_sliderLock = false;
    g_panelIdx = 0;

    float top = DrawPill();
    top = (top > 0.f) ? top + U(6.f) : U(10.f);
    DrawEsp(top);                                // ESP overlay: drawn even when the menu is closed

    // open / close animation
    float tgt = s.open ? 1.f : 0.f;
    if (g_openT < tgt)      g_openT = fminf(tgt, g_openT + dt / 0.34f);
    else if (g_openT > tgt) g_openT = fmaxf(tgt, g_openT - dt / 0.20f);
    g_fast = s.open || g_openT > 0.001f || g_tabT < 1.f;
    if (g_espActive) g_fast = true;              // keep 60fps while ESP is drawing
    if (g_openT <= 0.001f) return;
    float alpha = EaseOut(g_openT);
    float eb = s.open ? EaseBack(g_openT) : EaseOut(g_openT);

    // tab change animation
    if (g_lastTab != s.tab) { g_lastTab = s.tab; g_tabT = 0.f; g_resetScroll = true; }
    g_tabT = fminf(1.f, g_tabT + dt / 0.55f);

    float mw = fminf(U(720.f), io.DisplaySize.x - U(20.f));
    float mh = fminf(U(430.f), io.DisplaySize.y - top - U(10.f));

    if (!g_posInit) { g_pos = ImVec2((io.DisplaySize.x - mw) * 0.5f, top); g_posInit = true; g_lastDrawPos = g_pos; }

    // drag the whole window by its header (raw touch, independent of ImGui item state)
    if (g_openT > 0.5f) {
        const float hh = U(58.f);
        if (ImGui::IsMouseClicked(0)) {
            ImVec2 m = io.MousePos, a = g_lastDrawPos;
            bool inHeader = m.x >= a.x && m.x <= a.x + g_lastMw && m.y >= a.y && m.y <= a.y + hh;
            bool onSwitch = m.x >= a.x + g_lastMw - U(14.f + 54.f + 6.f);
            if (inHeader && !onSwitch) { g_dragging = true; g_dragOff = m - g_pos; }
        }
        if (g_dragging) {
            if (io.MouseDown[0]) g_pos = io.MousePos - g_dragOff;
            else g_dragging = false;
        }
    }
    g_pos.x = ImClamp(g_pos.x, -mw + U(90.f), io.DisplaySize.x - U(90.f));
    g_pos.y = ImClamp(g_pos.y, 0.f, io.DisplaySize.y - U(40.f));
    ImVec2 drawPos(g_pos.x, g_pos.y - (1.f - eb) * U(26.f));
    g_lastDrawPos = drawPos; g_lastMw = mw;

    // soft purple glow behind the window
    {
        ImDrawList* bgd = ImGui::GetBackgroundDrawList();
        for (int i = 0; i < 4; i++) {
            float ex = U(4.f) * (float)(i + 1);
            int al = (int)(16.f * (1.f - (float)i / 4.f) * alpha);
            bgd->AddRectFilled(ImVec2(drawPos.x - ex, drawPos.y - ex), ImVec2(drawPos.x + mw + ex, drawPos.y + mh + ex),
                               IM_COL32(100, 60, 255, al), U(16.f) + ex);
        }
    }

    ImGui::SetNextWindowSize(ImVec2(mw, mh), ImGuiCond_Always);
    ImGui::SetNextWindowPos(drawPos, ImGuiCond_Always);
    ImGui::SetNextWindowBgAlpha(s.menuAlpha);

    ImGui::PushStyleVar(ImGuiStyleVar_Alpha, ImMax(alpha, 0.02f));
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0, 0));
    ImGui::Begin("##arss", nullptr,
        ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoMove |
        ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse |
        ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoSavedSettings);
    ImGui::PopStyleVar();

    ImVec2 wp = ImGui::GetWindowPos(), ws = ImGui::GetWindowSize();
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const float headerH = U(58.f);
    const float pad = U(14.f);

    // drag area (whole header)
    ImGui::SetCursorPos(ImVec2(0, 0));
    ImGui::SetNextItemAllowOverlap();
    ImGui::InvisibleButton("##drag", ImVec2(ws.x, headerH));

    // logo + title
    {
        ImVec2 a0(wp.x + U(14.f), wp.y + U(11.f)), a1(wp.x + U(50.f), wp.y + U(47.f));
        if (g_logo) {
            dl->AddImageRounded(g_logo, a0, a1, ImVec2(0, 0), ImVec2(1, 1), Al(IM_COL32_WHITE), U(9.f));
        } else {
            ImVec2 lc(wp.x + U(32.f), wp.y + U(29.f));
            dl->AddTriangleFilled(ImVec2(lc.x, lc.y - U(14.f)), ImVec2(lc.x - U(13.f), lc.y + U(12.f)), ImVec2(lc.x + U(13.f), lc.y + U(12.f)),
                                  ImGui::GetColorU32(ImVec4(0.42f, 0.28f, 0.85f, 1)));
        }
    }
    ImGui::SetCursorPos(ImVec2(U(60.f), U(11.f)));
    ImGui::SetWindowFontScale(1.15f);
    ImGui::TextUnformatted("KrythonZ");
    ImGui::SetWindowFontScale(0.72f);
    ImGui::SetCursorPos(ImVec2(U(60.f), U(35.f)));
    ImGui::TextColored(kMuted, "%s", Tr(APP_SUB));
    ImGui::SetWindowFontScale(1.0f);

    // language quick switch (EN / TH)
    {
        float bw = U(54.f), bh = U(26.f);
        ImVec2 bp(wp.x + ws.x - bw - U(14.f), wp.y + (headerH - bh) * 0.5f);
        ImGui::SetCursorScreenPos(bp);
        bool tap = ImGui::InvisibleButton("##lang", ImVec2(bw, bh));
        float pr = Anim(ImGui::GetItemID() ^ 0xC33u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);
        dl->AddRectFilled(bp, ImVec2(bp.x + bw, bp.y + bh),
            ImGui::GetColorU32(ImLerp(ImVec4(0.115f, 0.105f, 0.185f, 1.f), kAccent, pr)), bh * 0.5f);
        dl->AddRect(bp, ImVec2(bp.x + bw, bp.y + bh), Al(IM_COL32(124, 77, 255, 150)), bh * 0.5f, 0, 1.f);
        const char* lbl = (s.lang == 1 && g_thaiOK) ? "TH" : "EN";
        ImVec2 ts = ImGui::CalcTextSize(lbl);
        dl->AddText(ImVec2(bp.x + (bw - ts.x) * 0.5f, bp.y + (bh - ts.y) * 0.5f), Al(IM_COL32(245, 245, 255, 255)), lbl);
        if (tap) {
            s.lang = (s.lang == 1) ? 0 : (g_thaiOK ? 1 : 0);
            SaveLang();
        }
    }

    // header line + moving shimmer
    dl->AddLine(ImVec2(wp.x, wp.y + headerH), ImVec2(wp.x + ws.x, wp.y + headerH), Al(IM_COL32(255, 255, 255, 18)));
    {
        float segW = ws.x * 0.30f;
        float sx = wp.x + (fmodf((float)ImGui::GetTime() * 0.40f, 1.3f) - 0.3f) * ws.x;
        float x0 = fmaxf(sx, wp.x), x1 = fminf(sx + segW, wp.x + ws.x), xm = (sx + sx + segW) * 0.5f;
        float y0 = wp.y + headerH - 1.f, y1 = wp.y + headerH + 1.f;
        ImU32 tr = Al(IM_COL32(124, 77, 255, 0)), ac = Al(IM_COL32(150, 110, 255, 230));
        if (xm > x0) dl->AddRectFilledMultiColor(ImVec2(x0, y0), ImVec2(fminf(xm, x1), y1), tr, ac, ac, tr);
        if (x1 > xm) dl->AddRectFilledMultiColor(ImVec2(fmaxf(xm, x0), y0), ImVec2(x1, y1), ac, tr, tr, ac);
    }

    // tab sidebar (vertical, on the left, sliding highlight)
    const float sideW = U(150.f), tabH = U(38.f), tabGap = U(8.f);
    const float sideY = headerH + U(14.f);
    {
        const char* tabs[2] = { Tr(TAB_ESP), Tr(TAB_SETTINGS) };
        const int   tabN = 2;
        if (!g_indInit) { g_indIdx = (float)s.tab; g_indInit = true; }
        g_indIdx += ((float)s.tab - g_indIdx) * (1.f - expf(-13.f * dt));
        float hx = wp.x + pad;
        float hy = wp.y + sideY + g_indIdx * (tabH + tabGap);
        dl->AddRectFilled(ImVec2(hx, hy), ImVec2(hx + sideW, hy + tabH), ImGui::GetColorU32(kAccent), U(10.f));
        for (int i = 0; i < tabN; i++) {
            ImGui::SetCursorPos(ImVec2(pad, sideY + (float)i * (tabH + tabGap)));
            if (TabButton(tabs[i], s.tab == i, ImVec2(sideW, tabH))) s.tab = i;
        }
    }

    // content (drag anywhere to scroll, with inertia)
    const float contentX = pad + sideW + U(12.f);
    const float contentY = sideY;
    const float contentH = ws.y - contentY - U(14.f);
    const float cw = ws.x - contentX - pad;
    ImGui::SetCursorPos(ImVec2(contentX, contentY));
    if (g_resetScroll) { g_scrContent.scroll = 0.f; g_scrContent.vel = 0.f; g_resetScroll = false; }
    {
        ImVec2 r0(wp.x + contentX, wp.y + contentY);
        TouchScrollUpdate(g_scrContent, r0, ImVec2(r0.x + cw, r0.y + contentH));
    }
    ImGui::BeginChild("##content", ImVec2(cw, contentH), false,
                      ImGuiWindowFlags_NoBackground | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    TouchScrollBegin(g_scrContent);

    float avail = ImGui::GetContentRegionAvail().x - U(6.f);
    switch (s.tab) {
        case 1:  PageSettings(avail); break;
        default: PageEsp(avail);      break;      // tab 0 = ESP (first)
    }
    ImGui::Dummy(ImVec2(0, U(10.f)));
    ScrollIndicator(g_scrContent);
    ImGui::EndChild();
    ImGui::End();
    ImGui::PopStyleVar();   // alpha
}

// touches outside any ImGui window pass through to the app
inline bool HitTest(float x, float y) {
    ImGuiContext* g = ImGui::GetCurrentContext();
    if (!g) return false;
    for (ImGuiWindow* w : g->Windows) {
        if (!w->WasActive || w->Hidden || (w->Flags & ImGuiWindowFlags_ChildWindow)) continue;
        if (w->Rect().Contains(ImVec2(x, y))) return true;
    }
    return false;
}

} // namespace ArssMenu

// ---- embedded KZ logo: kLogoB64 (128x128 PNG, base64) lives in logo.h ----
#include "logo.h"
// ============================================================
//  Metal overlay
// ============================================================
@interface ArssView : MTKView <MTKViewDelegate>
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@end

@implementation ArssView

- (instancetype)initWithFrame:(CGRect)frame {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    self = [super initWithFrame:frame device:dev];
    if (!self) return nil;

    self.queue = [dev newCommandQueue];
    self.delegate = self;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.clearColor = MTLClearColorMake(0, 0, 0, 0);
    self.colorPixelFormat = MTLPixelFormatBGRA8Unorm;
    self.preferredFramesPerSecond = 60;
    self.layer.opaque = NO;

    IMGUI_CHECKVERSION();
    ImGui::CreateContext();
    ImGuiIO &io = ImGui::GetIO();
    io.IniFilename = nullptr;
    io.ConfigInputTrickleEventQueue = true;    // MUST stay true: touch down/up and the 'pointer left' event arrive together, otherwise taps are dropped (only scrolling works)

    CGFloat sc = UIScreen.mainScreen.nativeScale;
    const char *fonts[] = {
        "/System/Library/Fonts/Core/SFUI.ttf",
        "/System/Library/Fonts/Core/Helvetica.ttc",
        "/System/Library/Fonts/Core/HelveticaNeue.ttc",
        "/System/Library/Fonts/Core/Avenir.ttc"
    };
    ImFont *font = nullptr;
    for (const char *path : fonts) {
        if (FILE *f = fopen(path, "rb")) {
            fclose(f);
            font = io.Fonts->AddFontFromFileTTF(path, 15.0f * sc * ArssMenu::kS);
            if (font) break;
        }
    }
    if (!font) {
        ImFontConfig cfg; cfg.SizePixels = 15.0f * sc * ArssMenu::kS;
        io.Fonts->AddFontDefault(&cfg);
    }

    // Thai glyphs: merge a Thai-capable font into the base font.
    // A file you provide wins (Documents/ArssThai.ttf or ArssThai.ttf inside the app bundle);
    // otherwise the system Thai fonts are tried. If none loads, the menu simply stays in English.
    {
        static const ImWchar thaiRange[] = { 0x0E01, 0x0E5B, 0 };
        NSMutableArray<NSString *> *cands = [NSMutableArray array];
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (docs) [cands addObject:[docs stringByAppendingPathComponent:@"ArssThai.ttf"]];
        NSString *res = [NSBundle.mainBundle pathForResource:@"ArssThai" ofType:@"ttf"];
        if (res) [cands addObject:res];
        [cands addObjectsFromArray:@[
            @"/var/jb/Library/Application Support/ArssMenu/ArssThai.ttf",
            @"/Library/Application Support/ArssMenu/ArssThai.ttf",
            @"/System/Library/Fonts/LanguageSupport/Thonburi.ttc",
            @"/System/Library/Fonts/Core/Thonburi.ttc",
            @"/System/Library/Fonts/LanguageSupport/Ayuthaya.ttf",
            @"/System/Library/Fonts/LanguageSupport/Krungthep.ttf",
        ]];
        for (NSString *p in cands) {
            const char *path = p.fileSystemRepresentation;
            FILE *f = fopen(path, "rb");
            if (!f) continue;
            fclose(f);
            ImFontConfig mc; mc.MergeMode = true; mc.PixelSnapH = true;
            if (io.Fonts->AddFontFromFileTTF(path, 15.0f * sc * ArssMenu::kS, &mc, thaiRange)) {
                ArssMenu::g_thaiOK = true;
                break;
            }
        }
    }
#if defined(IMGUI_VERSION_NUM) && IMGUI_VERSION_NUM < 19200
    if (ArssMenu::g_thaiOK) {                         // Thai marks: add the shifted glyph copies (see ThaiShape)
        io.Fonts->Build();
        ArssMenu::g_thaiShapeOK = ArssMenu::BuildThaiMarks(io.Fonts->Fonts.Size > 0 ? io.Fonts->Fonts[0] : nullptr);
    }
#endif
    io.FontGlobalScale = 1.0f / sc;

    ArssMenu::ApplyStyle();
    ArssMenu::LoadLang();
    ImGui_ImplMetal_Init(dev);

    // load embedded logo into a Metal texture
    NSData *png = [[NSData alloc] initWithBase64EncodedString:@(kLogoB64) options:0];
    if (png) {
        MTKTextureLoader *loader = [[MTKTextureLoader alloc] initWithDevice:dev];
        NSError *err = nil;
        static id<MTLTexture> sLogoTex = nil;   // keep alive
        sLogoTex = [loader newTextureWithData:png
                                      options:@{MTKTextureLoaderOptionSRGB: @NO,
                                                MTKTextureLoaderOptionGenerateMipmaps: @NO}
                                        error:&err];
        if (sLogoTex) ArssMenu::g_logo = (ImTextureID)(__bridge void *)sLogoTex;
    }
    return self;
}

- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size {}

- (void)drawInMTKView:(MTKView *)view {
    ImGuiIO &io = ImGui::GetIO();
    CGFloat sc = view.window.screen.nativeScale ?: UIScreen.mainScreen.nativeScale;
    io.DisplaySize = ImVec2(view.bounds.size.width, view.bounds.size.height);
    io.DisplayFramebufferScale = ImVec2(sc, sc);
    ArssMenu::g_safeTop = (float)fmax(view.safeAreaInsets.top, view.window.safeAreaInsets.top);

    // 60fps only while ESP is drawing (boxes must follow the game); menu / pill: 30fps (less GPU load)
    NSInteger want = ArssMenu::g_espActive ? 60 : 30;
    if (view.preferredFramesPerSecond != want) view.preferredFramesPerSecond = want;
    io.DeltaTime = 1.0f / (float)want;

    MTLRenderPassDescriptor *rpd = view.currentRenderPassDescriptor;
    id<MTLCommandBuffer> cb = [self.queue commandBuffer];
    if (!rpd) { [cb commit]; return; }

    ImGui_ImplMetal_NewFrame(rpd);
    ImGui::NewFrame();
    ArssMenu::Draw();
    ImGui::Render();

    // nothing on screen now and nothing last frame: do not touch the GPU at all
    ImDrawData *dd = ImGui::GetDrawData();
    static bool sHadContent = false;
    const bool hasContent = dd && dd->TotalVtxCount > 0;
    if (!hasContent && !sHadContent) return;
    sHadContent = hasContent;

    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
    ImGui_ImplMetal_RenderDrawData(dd, cb, enc);
    [enc endEncoding];
    [cb presentDrawable:view.currentDrawable];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {            // GPU errors of OUR command buffers -> SETTINGS > DEBUG report
        if (b.error) { ArssMenu::g_mtlErrCode.store((long)b.error.code); ArssMenu::g_mtlErrN.fetch_add(1); }
    }];
    [cb commit];
}

- (void)feed:(NSSet<UITouch *> *)touches phase:(int)phase {
    UITouch *t = touches.anyObject;
    if (!t) return;
    CGPoint p = [t locationInView:self];
    ImGuiIO &io = ImGui::GetIO();
    io.AddMousePosEvent((float)p.x, (float)p.y);
    if (phase == 1) io.AddMouseButtonEvent(0, true);
    if (phase == 2) {
        io.AddMouseButtonEvent(0, false);
        io.AddMousePosEvent(-FLT_MAX, -FLT_MAX);
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e     { [self feed:t phase:1]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e     { [self feed:t phase:0]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e     { [self feed:t phase:2]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)e { [self feed:t phase:2]; }
@end

@interface ArssWindow : UIWindow
@end
@implementation ArssWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!ArssMenu::HitTest((float)point.x, (float)point.y)) return nil;
    return [super hitTest:point withEvent:event];
}
@end

static ArssWindow *gWindow = nil;
static UITextField *gSecureField = nil;   // secure text field whose canvas hosts the overlay
static void MenuApplyCaptureState();

// The overlay window sits above the game, and iOS asks the TOP window's root view controller which orientations are
// allowed. A plain UIViewController allows portrait, so the landscape-only game could be turned upright. Forward the
// question to the game's own root view controller so the overlay never changes the game's orientation rules.
@interface ArssVC : UIViewController
@end
@implementation ArssVC
- (UIViewController *)gameVC {
    UIViewController *best = nil;
    for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)sc).windows) {
            if (w == gWindow || !w.rootViewController) continue;
            if (w.isKeyWindow) return w.rootViewController;
            if (!best) best = w.rootViewController;
        }
    }
    return best;
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *g = [self gameVC];
    return g ? g.supportedInterfaceOrientations : UIInterfaceOrientationMaskLandscape;
}
- (BOOL)shouldAutorotate {
    UIViewController *g = [self gameVC];
    return g ? g.shouldAutorotate : YES;
}
@end

static void ArssStart(int attempt) {
    UIWindowScene *scene = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)s;
            break;
        }
    }
    if (!scene) {
        if (attempt < 30)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                ArssStart(attempt + 1);
            });
        return;
    }
    gWindow = [[ArssWindow alloc] initWithWindowScene:scene];
    gWindow.frame = scene.coordinateSpace.bounds;
    gWindow.windowLevel = UIWindowLevelAlert + 100;
    gWindow.backgroundColor = UIColor.clearColor;

    UIViewController *vc = [ArssVC new];
    UIView *container = [[UIView alloc] initWithFrame:gWindow.bounds];
    container.backgroundColor = UIColor.clearColor;
    vc.view = container;
    ArssView *menu = [[ArssView alloc] initWithFrame:container.bounds];
    menu.backgroundColor = UIColor.clearColor;

    // Content placed inside the private canvas of a secure UITextField is shown on the device
    // but left out of screen recordings, AirPlay mirroring and screenshots.
    UITextField *tf = [[UITextField alloc] initWithFrame:container.bounds];
    tf.secureTextEntry = YES;
    tf.backgroundColor = UIColor.clearColor;
    tf.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container addSubview:tf];
    [tf layoutIfNeeded];
    UIView *canvas = nil;
    for (UIView *sv in tf.subviews) {
        NSString *cn = NSStringFromClass(sv.class);
        if ([cn containsString:@"CanvasView"] || [cn containsString:@"ContentView"]) { canvas = sv; break; }
    }
    if (!canvas) canvas = tf.subviews.firstObject;
    if (canvas) {
        canvas.userInteractionEnabled = YES;
        canvas.backgroundColor = UIColor.clearColor;
        menu.frame = canvas.bounds;
        menu.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [canvas addSubview:menu];
        gSecureField = tf;
    } else {
        [tf removeFromSuperview];            // structure not found on this iOS: show normally
        [container addSubview:menu];
    }
    gWindow.rootViewController = vc;
    gWindow.hidden = NO;
    MenuApplyCaptureState();
}

// The overlay always stays visible on the device. The secure canvas (which keeps it out of captures)
// is switched on only while the screen is being recorded or mirrored (UIScreen.isCaptured), so a plain
// screenshot taken outside a recording still shows the menu.
static void MenuApplyCaptureState() {
    if (!gSecureField) return;
    BOOL want = gHideOnCapture && UIScreen.mainScreen.isCaptured;
    if (gSecureField.secureTextEntry != want) gSecureField.secureTextEntry = want;
    if (gWindow && gWindow.hidden) gWindow.hidden = NO;
}

static void MenuStartCaptureWatch() {
    [[NSNotificationCenter defaultCenter] addObserverForName:UIScreenCapturedDidChangeNotification
                                                      object:nil
                                                       queue:NSOperationQueue.mainQueue
                                                  usingBlock:^(NSNotification *n) { MenuApplyCaptureState(); }];
    NSTimer *t = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *timer) {
        MenuApplyCaptureState();
    }];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
}

__attribute__((constructor)) static void ArssInit() {
    // status row only: is a hook engine loaded in this process?
    gSubstrateFound = (dlsym(RTLD_DEFAULT, "MSHookFunction") != nullptr);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ArssStart(0);
        MenuStartCaptureWatch();
    });
}
