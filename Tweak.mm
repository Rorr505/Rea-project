// ============================================================
//  Tweak.mm  -  ONE-FILE ImGui (Metal) menu for iOS dylib
//  - Rounded purple UI (RADAR / TRIGGER & BHOP / HUD / SETTINGS)
//  - Top-center pill: [avatar] . A . B  + tap to open/close menu
//  - UI scaled to 70%, smooth animations, touch-drag scrolling
//  UI only. Set the counter from your own code:
//      ArssMenu::S().countA = 16;  ArssMenu::S().countB = 0;
// ============================================================
#ifndef IMGUI_DEFINE_MATH_OPERATORS
#define IMGUI_DEFINE_MATH_OPERATORS
#endif
#import <UIKit/UIKit.h>
#import <MetalKit/MetalKit.h>
#include <float.h>
#include <math.h>
#include <stdio.h>
#include "imgui.h"
#include "imgui_internal.h"
#include "imgui_impl_metal.h"

namespace ArssMenu {

// ---- global UI scale (70%) ----
static constexpr float kS = 0.70f;
inline float U(float x) { return x * kS; }

static const ImVec4 kAccent  = ImVec4(0.486f, 0.302f, 1.000f, 1.0f);
static const ImVec4 kAccent2 = ImVec4(0.250f, 0.620f, 0.950f, 1.0f);
static const ImVec4 kMuted   = ImVec4(0.600f, 0.600f, 0.700f, 1.0f);
static const ImVec4 kStatus  = ImVec4(0.450f, 0.700f, 1.000f, 1.0f);

struct State {
    bool open = true;
    int  tab  = 0;
    bool antiOBS = false;

    // pill
    bool showPill = true;
    int  countA = 0;               // <- first number  (set from your logic)
    int  countB = 0;               // <- second number (set from your logic)

    // radar display
    bool  enableRadar = true;
    int   radarMode = 0;
    float markerDot = 1.37f;
    bool  offscreenArrows = true;
    float arrowSize = 9.1f;
    bool  showCrosshair = true;
    float crosshairThick = 1.0f;
    // radar colors
    int   colorMode = 0;
    bool  enemyBorder = true;
    float borderThick = 2.2f;
    float crosshairCol[3] = {1.f, 1.f, 1.f};
    float enemyBorderCol[3] = {0.62f, 0.12f, 1.f};
    // elements
    bool  showNames = true, showHealth = true, showBomb = true, showKits = true;
    float infoScale = 0.94f;
    // trigger & bhop
    bool  triggerEnable = false;  float triggerDelay = 35.f;
    bool  bhopEnable = false;     bool autoStrafe = false;
    // hud
    bool  hudWatermark = true, hudKeybinds = false, hudSpectators = false;
    float hudScale = 1.0f;
    // settings
    bool  saveOnExit = true;
    float menuAlpha = 1.0f;
};
inline State& S() { static State s; return s; }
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

// ---------------- touch scrolling (drag anywhere, inertia) ----------------
struct ScrollState {
    float vel = 0.f, scrollAtClick = 0.f, bar = 0.f;
    bool  armed = false, dragging = false;
};
inline ScrollState g_scrSide, g_scrContent;
inline bool g_scrolling = false;        // a touch-scroll gesture is in progress
inline bool g_sliderLock = false;       // a slider is being dragged horizontally
inline bool g_sliderLockPrev = false;
static constexpr float kDragThr = 6.f;  // points before a touch becomes a gesture

inline void TouchScroll(ScrollState& st) {
    ImGuiIO& io = ImGui::GetIO();
    float dt = io.DeltaTime;
    float maxY = ImGui::GetScrollMaxY();

    if (ImGui::IsMouseClicked(0) && ImGui::IsWindowHovered(ImGuiHoveredFlags_ChildWindows)) {
        st.armed = true; st.dragging = false; st.vel = 0.f;
        st.scrollAtClick = ImGui::GetScrollY();
    }
    if (st.armed) {
        if (io.MouseDown[0]) {
            ImVec2 d = io.MousePos - io.MouseClickedPos[0];
            if (!st.dragging && !g_sliderLockPrev && fabsf(d.y) > kDragThr && fabsf(d.y) >= fabsf(d.x)) {
                st.dragging = true; g_scrolling = true;
            }
            if (st.dragging) {
                ImGui::ClearActiveID();   // cancel taps on checkboxes/buttons under the finger
                float target = ImClamp(st.scrollAtClick - d.y, 0.f, maxY);
                float prev = ImGui::GetScrollY();
                ImGui::SetScrollY(target);
                float v = (target - prev) / dt;
                st.vel = ImLerp(st.vel, ImClamp(v, -3000.f, 3000.f), 0.4f);
            }
        } else {
            st.armed = false; st.dragging = false; g_scrolling = false;
        }
    } else if (fabsf(st.vel) > 6.f) {      // inertia after release
        float ny = ImClamp(ImGui::GetScrollY() + st.vel * dt, 0.f, maxY);
        ImGui::SetScrollY(ny);
        if (ny <= 0.f || ny >= maxY) st.vel = 0.f;
        st.vel *= expf(-3.2f * dt);
    } else {
        st.vel = 0.f;
    }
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
inline bool Switch(const char* id, bool* v) {
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    const float w = U(44.f), h = U(22.f);
    bool changed = false;
    if (ImGui::InvisibleButton(id, ImVec2(w, h))) { *v = !*v; changed = true; }
    ImGuiID gid = ImGui::GetItemID();
    float t  = Anim(gid ^ 0xA11u, *v ? 1.f : 0.f, 16.f);
    float pr = Anim(gid ^ 0xB22u, ImGui::IsItemActive() ? 1.f : 0.f, 22.f);

    ImU32 bg = ImGui::GetColorU32(ImLerp(ImVec4(0.88f, 0.88f, 0.92f, 1.f), kAccent, t));
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h), bg, h * 0.5f);
    float r  = h * 0.5f - U(4.f) + pr * U(1.5f);
    float kx = p.x + h * 0.5f + (w - h) * t;
    if (t > 0.02f)
        dl->AddCircleFilled(ImVec2(kx, p.y + h * 0.5f), r + U(3.5f), Al(IM_COL32(150, 110, 255, (int)(60.f * t))), 20);
    ImU32 knob = ImGui::GetColorU32(ImLerp(ImVec4(0.08f, 0.08f, 0.13f, 1.f), ImVec4(1, 1, 1, 1), t));
    dl->AddCircleFilled(ImVec2(kx, p.y + h * 0.5f), r, knob, 24);
    return changed;
}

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

inline void ColorRow(const char* label, float* c) {
    ImGui::PushID(label);
    ImVec4 col(c[0], c[1], c[2], 1.f);
    if (ImGui::ColorButton("##b", col, ImGuiColorEditFlags_NoAlpha | ImGuiColorEditFlags_NoTooltip, ImVec2(U(28.f), U(28.f))))
        ImGui::OpenPopup("##p");
    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);
    if (ImGui::BeginPopup("##p")) {
        ImGui::SetNextItemWidth(U(200.f));
        ImGui::ColorPicker3("##pick", c, ImGuiColorEditFlags_NoSidePreview | ImGuiColorEditFlags_NoSmallPreview);
        ImGui::EndPopup();
    }
    ImGui::PopID();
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
    float nudge = U(3.f) * st;   // selected tab text slides a bit
    dl->AddText(ImVec2(p.x + (sz.x - ts.x) * 0.5f + nudge, p.y + (sz.y - ts.y) * 0.5f), ImGui::GetColorU32(tc), label);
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

// ---------------- pages ----------------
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

inline void PageRadar(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("RADAR DISPLAY", w);
            Check("Enable Radar", &s.enableRadar);
            static const char* modes[] = {"In-Game (HUD Sync)", "Standalone", "Overlay"};
            ComboRow("Radar Mode", &s.radarMode, modes, 3);
            SliderRow("Marker Dot Size", &s.markerDot, 0.5f, 3.0f, "%.2fx");
            Check("Offscreen Arrows", &s.offscreenArrows);
            SliderRow("Arrow Size", &s.arrowSize, 2.f, 20.f, "%.1f");
            Check("Show Crosshair", &s.showCrosshair);
            SliderRow("Crosshair Thickness", &s.crosshairThick, 0.5f, 5.f, "%.1f px");
            EndPanel();

            BeginPanel("MAP REPOSITORY UPDATER", w);
            ImGui::PushTextWrapPos(0.f);
            ImGui::TextColored(kMuted, "Maps are synced directly with GitHub");
            ImGui::TextColored(kMuted, "Anyqwer/mapname.");
            ImGui::TextColored(kStatus, "Status: Maps are up to date");
            ImGui::PopTextWrapPos();
            if (ActionButton("Sync & Download Maps from GitHub", ImVec2(-1, U(34.f)))) {
                // TODO: start your map sync here
            }
            EndPanel();
        },
        [&](float w) {
            BeginPanel("RADAR COLORS", w);
            static const char* cm[] = {"Team Colors", "Static", "Health"};
            ComboRow("Color Mode", &s.colorMode, cm, 3, 0.56f);
            Check("Enemy Border Outline", &s.enemyBorder);
            SliderRow("Border Thickness", &s.borderThick, 0.5f, 6.f, "%.1f");
            ImGui::PushTextWrapPos(0.f);
            ImGui::TextColored(kMuted, "Teammates and enemies tinted using competitive palette.");
            ImGui::PopTextWrapPos();
            ColorRow("Crosshair Color", s.crosshairCol);
            ColorRow("Enemy Border Color", s.enemyBorderCol);
            EndPanel();

            BeginPanel("ELEMENTS & ICONS", w);
            Check("Show Player Names", &s.showNames);
            Check("Show Player Health Bars", &s.showHealth);
            Check("Show Bomb & Defusal State", &s.showBomb);
            Check("Show Dropped Defuse Kits", &s.showKits);
            SliderRow("Radar Info Scale", &s.infoScale, 0.5f, 2.f, "%.2fx");
            EndPanel();
        });
}

inline void PageTrigger(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("TRIGGER", w);
            Check("Enable Trigger", &s.triggerEnable);
            SliderRow("Delay", &s.triggerDelay, 0.f, 200.f, "%.0f ms");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("BHOP", w);
            Check("Enable Bhop", &s.bhopEnable);
            Check("Auto Strafe", &s.autoStrafe);
            EndPanel();
        });
}

inline void PageHud(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("HUD WIDGETS", w);
            Check("Watermark", &s.hudWatermark);
            Check("Keybind List", &s.hudKeybinds);
            Check("Spectator List", &s.hudSpectators);
            EndPanel();
        },
        [&](float w) {
            BeginPanel("LAYOUT", w);
            SliderRow("HUD Scale", &s.hudScale, 0.5f, 2.f, "%.2fx");
            EndPanel();
        });
}

inline void PageSettings(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("SETTINGS", w);
            Check("Show Top Pill", &s.showPill);
            Check("Save Config On Exit", &s.saveOnExit);
            SliderRow("Menu Opacity", &s.menuAlpha, 0.4f, 1.f, "%.2f");
            if (ActionButton("Hide Menu", ImVec2(-1, U(34.f)))) s.open = false;
            EndPanel();
        },
        [&](float w) {
            BeginPanel("ABOUT", w);
            ImGui::TextColored(kMuted, "ARSS Radar UI");
            ImGui::TextColored(kMuted, "ImGui + Metal / iOS dylib");
            EndPanel();
        });
}

// ---------------- top-center pill: [avatar] . A . B  (tap = open/close menu) ----------------
inline float DrawPill() {   // returns bottom y of pill
    State& s = S();
    ImGuiIO& io = ImGui::GetIO();
    if (!s.showPill) return 0.f;

    char a[16], b[16];
    snprintf(a, sizeof(a), "%d", s.countA);
    snprintf(b, sizeof(b), "%d", s.countB);
    ImFont* font = ImGui::GetFont();
    float fs = ImGui::GetFontSize();
    const float cs = 1.3f;
    float minW = ImGui::CalcTextSize("00").x * cs;
    float ta = fmaxf(ImGui::CalcTextSize(a).x * cs, minW);
    float tb = fmaxf(ImGui::CalcTextSize(b).x * cs, minW);
    float th = ImGui::CalcTextSize("0").y * cs;

    const float h = U(46.f), av = U(32.f), pad = U(8.f), gap = U(22.f), dotW = U(6.f), dotG = U(10.f);
    float w = pad + av + gap + dotW + dotG + ta + gap + dotW + dotG + tb + gap;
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

    ImU32 dotCol = IM_COL32(150, 110, 255, 255);
    ImU32 txtCol = IM_COL32(244, 244, 252, 255);

    // . A
    dl->AddCircleFilled(ImVec2(x + dotW * 0.5f, cy), U(2.6f), dotCol, 12);
    x += dotW + dotG;
    dl->AddText(font, fs * cs, ImVec2(x, cy - th * 0.5f), txtCol, a);
    x += ta + gap;

    // . B
    dl->AddCircleFilled(ImVec2(x + dotW * 0.5f, cy), U(2.6f), dotCol, 12);
    x += dotW + dotG;
    dl->AddText(font, fs * cs, ImVec2(x, cy - th * 0.5f), txtCol, b);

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

inline void Draw() {
    ImGuiIO& io = ImGui::GetIO();
    State& s = S();
    float dt = io.DeltaTime;

    g_sliderLockPrev = g_sliderLock;
    g_sliderLock = false;
    g_panelIdx = 0;

    float top = DrawPill();
    top = (top > 0.f) ? top + U(6.f) : U(10.f);

    // open / close animation
    float tgt = s.open ? 1.f : 0.f;
    if (g_openT < tgt)      g_openT = fminf(tgt, g_openT + dt / 0.34f);
    else if (g_openT > tgt) g_openT = fmaxf(tgt, g_openT - dt / 0.20f);
    g_fast = s.open || g_openT > 0.001f || g_tabT < 1.f;
    if (g_openT <= 0.001f) return;
    float alpha = EaseOut(g_openT);
    float eb = s.open ? EaseBack(g_openT) : EaseOut(g_openT);

    // tab change animation
    if (g_lastTab != s.tab) { g_lastTab = s.tab; g_tabT = 0.f; g_resetScroll = true; }
    g_tabT = fminf(1.f, g_tabT + dt / 0.55f);

    float mw = fminf(U(720.f), io.DisplaySize.x - U(20.f));
    float mh = fminf(U(430.f), io.DisplaySize.y - top - U(10.f));

    if (!g_posInit) { g_pos = ImVec2((io.DisplaySize.x - mw) * 0.5f, top); g_posInit = true; }
    g_pos.x = ImClamp(g_pos.x, -mw + U(90.f), io.DisplaySize.x - U(90.f));
    g_pos.y = ImClamp(g_pos.y, 0.f, io.DisplaySize.y - U(40.f));
    ImVec2 drawPos(g_pos.x, g_pos.y - (1.f - eb) * U(26.f));

    // soft purple glow behind the window
    {
        ImDrawList* bgd = ImGui::GetBackgroundDrawList();
        for (int i = 0; i < 6; i++) {
            float ex = U(3.f) * (float)(i + 1);
            int al = (int)(14.f * (1.f - (float)i / 6.f) * alpha);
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

    // drag area (whole header)
    ImGui::SetCursorPos(ImVec2(0, 0));
    ImGui::SetNextItemAllowOverlap();
    ImGui::InvisibleButton("##drag", ImVec2(ws.x, headerH));
    if (ImGui::IsItemActive()) g_pos += io.MouseDelta;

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
    ImGui::TextUnformatted("Any ^-^");
    ImGui::SetWindowFontScale(0.72f);
    ImGui::SetCursorPos(ImVec2(U(60.f), U(35.f)));
    ImGui::TextColored(kMuted, "CS2 ARSS RADAR");
    ImGui::SetWindowFontScale(1.0f);

    // Anti-OBS
    {
        float swW = U(44.f), swH = U(22.f);
        float swX = ws.x - swW - U(14.f);
        float tw = ImGui::CalcTextSize("Anti-OBS").x;
        ImGui::SetCursorPos(ImVec2(swX - U(8.f) - tw, (headerH - ImGui::GetTextLineHeight()) * 0.5f));
        ImGui::TextColored(ImVec4(0.85f, 0.85f, 0.92f, 1), "Anti-OBS");
        ImGui::SetCursorPos(ImVec2(swX, (headerH - swH) * 0.5f));
        Switch("##antiobs", &s.antiOBS);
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

    // sidebar (touch-scroll + sliding highlight)
    const float sideW = U(150.f), pad = U(14.f);
    ImGui::SetCursorPos(ImVec2(pad, headerH + U(14.f)));
    ImGui::BeginChild("##side", ImVec2(sideW, ws.y - headerH - U(28.f)), false,
                      ImGuiWindowFlags_NoBackground | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    TouchScroll(g_scrSide);
    {
        const float bh = U(38.f);
        ImVec2 org = ImGui::GetCursorScreenPos();
        float sp = ImGui::GetStyle().ItemSpacing.y;
        if (!g_indInit) { g_indIdx = (float)s.tab; g_indInit = true; }
        g_indIdx += ((float)s.tab - g_indIdx) * (1.f - expf(-13.f * dt));
        float y = org.y + g_indIdx * (bh + sp);
        float wdt = ImGui::GetContentRegionAvail().x;
        ImGui::GetWindowDrawList()->AddRectFilled(ImVec2(org.x, y), ImVec2(org.x + wdt, y + bh),
                                                  ImGui::GetColorU32(kAccent), U(10.f));
    }
    static const char* tabs[] = {"RADAR", "TRIGGER & BHOP", "HUD WIDGETS", "SETTINGS / MISC"};
    for (int i = 0; i < 4; i++)
        if (TabButton(tabs[i], s.tab == i, ImVec2(-1, U(38.f)))) s.tab = i;
    ScrollIndicator(g_scrSide);
    ImGui::EndChild();

    // content (drag anywhere to scroll, with inertia)
    float cx0 = pad + sideW + U(10.f);
    ImGui::SetCursorPos(ImVec2(cx0, headerH + U(14.f)));
    float cw = ws.x - cx0 - pad;
    ImGui::BeginChild("##content", ImVec2(cw, ws.y - headerH - U(28.f)), false,
                      ImGuiWindowFlags_NoBackground | ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    TouchScroll(g_scrContent);
    if (g_resetScroll) { ImGui::SetScrollY(0.f); g_scrContent.vel = 0.f; g_resetScroll = false; }

    float avail = ImGui::GetContentRegionAvail().x - U(6.f);
    switch (s.tab) {
        case 0: PageRadar(avail);     break;
        case 1: PageTrigger(avail);   break;
        case 2: PageHud(avail);       break;
        default: PageSettings(avail); break;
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

// ---- embedded KZ logo (128x128 PNG, base64) ----
static const char *kLogoB64 =
    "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";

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
    io.FontGlobalScale = 1.0f / sc;

    ArssMenu::ApplyStyle();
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
    ArssMenu::g_safeTop = (float)view.safeAreaInsets.top;

    // animating / menu open: 60fps, only pill showing: 30fps (saves battery)
    NSInteger want = ArssMenu::g_fast ? 60 : 30;
    if (view.preferredFramesPerSecond != want) view.preferredFramesPerSecond = want;
    io.DeltaTime = 1.0f / (float)want;

    MTLRenderPassDescriptor *rpd = view.currentRenderPassDescriptor;
    id<MTLCommandBuffer> cb = [self.queue commandBuffer];
    if (!rpd) { [cb commit]; return; }

    ImGui_ImplMetal_NewFrame(rpd);
    ImGui::NewFrame();
    ArssMenu::Draw();
    ImGui::Render();

    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
    ImGui_ImplMetal_RenderDrawData(ImGui::GetDrawData(), cb, enc);
    [enc endEncoding];
    [cb presentDrawable:view.currentDrawable];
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

    UIViewController *vc = [UIViewController new];
    vc.view = [[ArssView alloc] initWithFrame:gWindow.bounds];
    vc.view.backgroundColor = UIColor.clearColor;
    gWindow.rootViewController = vc;
    gWindow.hidden = NO;
}

__attribute__((constructor)) static void ArssInit() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        ArssStart(0);
    });
}
