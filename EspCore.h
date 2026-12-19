// ============================================================
//  EspCore.h  v2  -  ESP settings + overlay renderer + game-data slots
//
//  ติดตั้งแล้วในไฟล์ Tweak_UI_ESP (include ภายใน namespace ArssMenu, ก่อน DrawPill)
//    - ข้อความเมนู (MENU_STRINGS) เพิ่มแล้ว
//    - Draw() เรียก  DrawEsp(top)  และ  if (g_espActive) g_fast = true  แล้ว
//
//  เกม: CodeV 1.26.0 (Unreal Engine 4.26)   EspFetch() อยู่หัวข้อ C   ตาราง offset/RVA อยู่หัวข้อ B   |   kEspDemo = ค่าเริ่มต้นของโหมดจำลอง
//  การตั้งค่าบันทึกอัตโนมัติ (NSUserDefaults)
// ============================================================
#pragma once
// NOTE: included INSIDE namespace ArssMenu - do not #include system headers here (they are in Tweak_UI_ESP).

// ------------------------------------------------------------
//  A) SETTINGS
// ------------------------------------------------------------
// true = เปิดโหมดข้อมูลจำลอง (demo) เป็นค่าเริ่มต้น  |  false = อ่านข้อมูลจริงจากเกม
inline constexpr bool kEspDemo = false;

// ProcessEvent hook (CHAMS / spinner / camera-mode jobs run inside it, on the game thread):
//   0 = vtable-slot patch only (data page - works without JIT)
//   1 = Dobby inline hook on the base UObject::ProcessEvent while the process may patch code (CS_DEBUGGED), else vtable   <- default
//   2 = Dobby inline hook always (jailbreak / code-patching entitlement); falls back to vtable if Dobby fails
// Dobby is only available when ./dobby/libdobby.a was present at build time (see Makefile).
inline constexpr int kPEMode = 1;

// ===== AimMath (รวมจาก AimMath.h) =====
// ============================================================
//  AimMath.h  -  aimbot settings + pure math / target picking
//
//  No engine, no ImGui, no memory access: everything here can be unit-tested on a PC
//  (see AimMath_test.cpp).  Needs <math.h> and <stdint.h> to be included by the includer.
//  Included INSIDE namespace ArssMenu from EspCore.h - do not add system includes here.
//
//  Conventions (same as EspMem::W2S in EspCore.h):
//    Unreal axes: x = forward, y = right, z = up (cm).  Rotator = { Pitch, Yaw, Roll } in degrees.
//    Screen: origin top-left, +x right, +y down, pixels (ImGui points).  fov = HORIZONTAL degrees.
// ============================================================
struct AimCfg {
    bool  on = false;            // master switch (forced OFF on every game start, see EspLoad)
    int   mode = 1;              // 0 = always (while enabled), 1 = only while the game says the weapon in your hands is firing (see EspFire)
    int   bone = 0;              // index into EspEntity::bone[]: 0 head, 1 neck, 2 chest, 3 pelvis
    int   priority = 0;          // 0 closest to crosshair, 1 closest distance, 2 lowest health
    float fov = 8.f;             // circle radius around the screen centre, degrees (angle from the view axis)
    float smooth = 8.f;          // 1 = snap, bigger = slower (frame-rate independent, see StepAlpha)
    float maxSpeed = 540.f;      // hard cap on turn speed, degrees per second
    float maxDist = 150.f;       // metres
    bool  sticky = true;         // keep the current target while it stays inside 1.5x FOV
    bool  yawOnly = false;       // horizontal only
    bool  drawFov = true, drawTarget = true;
    bool  wallCheck = true;      // only aim at enemies the game itself is rendering (= not behind a wall), see EspVis
    float visTol = 0.15f;        // seconds: an enemy counts as visible if its mesh was rendered this recently
    float btnX = 0.84f, btnY = 0.55f, btnSize = 1.0f;    // (unused since the AIM button was removed - kept so saved settings keep their size)
};

namespace AimMath {

constexpr float kD2R = 0.01745329252f;
constexpr float kR2D = 57.2957795131f;

inline bool Fin(float x) { return x - x == 0.f; }                       // false for NaN / Inf

// angle -> (-180, 180]
inline float NormAxis(float a) {
    a = fmodf(a, 360.f);
    if (a > 180.f) a -= 360.f; else if (a <= -180.f) a += 360.f;
    return a;
}

// focal length in pixels for a horizontal FOV on a screen W pixels wide (same formula W2S uses)
inline float FocalPx(float W, float fovDeg) { return (W * 0.5f) / tanf(fovDeg * 0.5f * kD2R); }

// World angles (pitch, yaw, degrees) of the ray that leaves the camera through screen pixel (sx, sy).
// Inverse of EspMem::W2S for a point at any depth. Returns false for unusable input.
inline bool AnglesFromScreen(const float camRot[3], float fovDeg, float W, float H, float sx, float sy,
                             float& pitch, float& yaw) {
    if (!(W > 0.f) || !(H > 0.f) || !(fovDeg > 10.f && fovDeg < 170.f) || !Fin(sx) || !Fin(sy)) return false;
    const float sp = sinf(camRot[0] * kD2R), cp = cosf(camRot[0] * kD2R);
    const float sy_ = sinf(camRot[1] * kD2R), cy = cosf(camRot[1] * kD2R);
    const float sr = sinf(camRot[2] * kD2R), cr = cosf(camRot[2] * kD2R);
    // camera basis, identical to W2S
    const float fx = cp * cy,                      fy = cp * sy_,                      fz = sp;                       // forward
    const float rx = sr * sp * cy - cr * sy_,      ry = sr * sp * sy_ + cr * cy,       rz = -sr * cp;                 // right
    const float ux = -(cr * sp * cy + sr * sy_),   uy = cy * sr - cr * sp * sy_,       uz = cr * cp;                  // up
    const float fl = FocalPx(W, fovDeg);
    const float dxp = sx - W * 0.5f, dyp = H * 0.5f - sy;                       // pixels right / up of the centre
    const float dx = fx * fl + rx * dxp + ux * dyp;
    const float dy = fy * fl + ry * dxp + uy * dyp;
    const float dz = fz * fl + rz * dxp + uz * dyp;
    const float h = sqrtf(dx * dx + dy * dy);
    if (!(h > 1e-6f)) return false;
    yaw = atan2f(dy, dx) * kR2D;
    pitch = atan2f(dz, h) * kR2D;
    return Fin(pitch) && Fin(yaw);
}

// Fraction of the remaining angle to cover this frame. smooth <= 1 -> 1 (snap).
// Frame-rate independent: same speed at 30, 60 or 120 fps.
inline float StepAlpha(float smooth, float dt) {
    if (!(smooth > 1.f)) return 1.f;
    if (dt < 0.001f) dt = 0.001f; else if (dt > 0.1f) dt = 0.1f;
    return 1.f - powf(1.f - 1.f / smooth, dt * 60.f);
}

// scale (dp, dy) down so that the combined step never exceeds maxDeg
inline void LimitStep(float& dp, float& dy, float maxDeg) {
    const float m = sqrtf(dp * dp + dy * dy);
    if (m > maxDeg && m > 1e-6f) { const float k = maxDeg / m; dp *= k; dy *= k; }
}

// New control rotation = old + step.  Pitch is stored signed and clamped; yaw keeps the old range convention.
inline void ApplyStep(float oldPitch, float oldYaw, float dp, float dy, float& newPitch, float& newYaw) {
    float p = NormAxis(oldPitch) + dp;
    if (p > 89.f) p = 89.f; else if (p < -89.f) p = -89.f;
    float y = oldYaw + dy;
    if (oldYaw >= 0.f && oldYaw < 360.f) { y = fmodf(y, 360.f); if (y < 0.f) y += 360.f; }   // game keeps yaw in [0,360)
    newPitch = p; newYaw = y;
}

struct Cand { bool valid = false; float sx = 0, sy = 0, dist = 0, hp = 0; uintptr_t id = 0; };

// Index of the target to aim at, or -1.  radiusPx = FOV circle radius on screen.
// Candidate must be inside the circle; a locked target (sticky) stays valid up to 1.5x the radius.
inline int Pick(const Cand* c, int n, float cx, float cy, float radiusPx, int priority, uintptr_t lockId, bool sticky) {
    auto sd = [&](const Cand& k) { const float x = k.sx - cx, y = k.sy - cy; return sqrtf(x * x + y * y); };
    if (sticky && lockId) {
        for (int i = 0; i < n; i++)
            if (c[i].valid && c[i].id == lockId && sd(c[i]) <= radiusPx * 1.5f) return i;
    }
    int best = -1; float bestScore = 0.f;
    for (int i = 0; i < n; i++) {
        if (!c[i].valid) continue;
        const float s = sd(c[i]);
        if (s > radiusPx) continue;
        const float score = priority == 1 ? c[i].dist : (priority == 2 ? c[i].hp : s);
        if (best < 0 || score < bestScore) { best = i; bestScore = score; }
    }
    return best;
}

} // namespace AimMath
// ===== end AimMath =====

struct EspCfg {
    // features
    bool  name = true, health = true, box = true, skeleton = false, weapon = false, distance = true;
    // tracking
    bool  line = false, arrow = true, viewDir = true, behindWall = true, count = true, radar = true;
    // style
    int   boxStyle = 1, color = 0, linePos = 0, healthSide = 0;     // box: 0 full 1 corner 2 round / side: 0 left 1 right
    float thick = 1.3f, opacity = 0.92f, cornerLen = 0.28f, skelAlpha = 0.8f;
    bool  shadow = true;
    bool  visColor = true;       // green = visible, red = behind a wall (needs the wall check to be calibrated)
    // text
    float textSize = 0.80f, labelMax = 8.f;
    bool  textBg = true;
    // distance
    float maxDist = 300.f, hiddenDim = 0.55f;
    bool  fade = true;
    // radar
    float radarSize = 1.0f, radarRange = 150.f;
    int   radarPos = 0;                                              // 0 TL 1 TR 2 BL 3 BR
    bool  demo = kEspDemo;                                           // true = ตัวอย่างจำลอง (ปกติปิด)
    bool  dbgOn = true, dbgScreen = false;                           // DEBUG: บันทึก log / แสดงสถานะบนจอ (SETTINGS > DEBUG)
    bool  readGame = true;                                           // false = ไม่แตะเกมเลย (ไม่อ่าน/ไม่เรียกเมธอด) - ใช้แยกว่าเกมแครชเพราะ ESP หรือไม่
    int   preset = 1;
    bool  chams = false;                                             // CHAMS: เปิด outline ของเกมให้ศัตรู (เห็นทะลุ)
    int   chamsMode = 0;                                             // 0 = ศัตรู / 1 = ศัตรู + เพื่อนทีม
    bool  tpp = false;                                               // TPP: บังคับกล้องมุมมองบุคคลที่สาม
    bool  spin = false;                                              // ตัวหมุน: หมุนโมเดลตัวละครของเรา (เห็นเฉพาะในเครื่องเรา)
    float spinSpeed = 360.f;                                         // องศา/วินาที
    bool  wskin = false;                                             // สกินอาวุธ: เปลี่ยน WeaponAvatarID ของอาวุธที่ถืออยู่ (เห็นเฉพาะในเครื่องเรา)
    int   wskinId = 0;                                               // 0 = ไม่เปลี่ยน (แค่แสดงข้อมูล)
    int   wskinTarget = 0;                                           // WeaponID ที่จะใส่สกิน (0 = ทุกอาวุธ)
    int   wskinMode = 0;                                             // วิธีรีเฟรช: 0 = dirty + MarkNeedRefreshMesh / 1 = PutOnEquipment
    AimCfg aim;                                                      // AIMBOT: ค่าตั้งทั้งหมดอยู่ใน AimMath.h (ปิดเสมอเมื่อเริ่มเกม)
};

#define ESP_CFG_KEY @"ArssEspCfg"
inline void EspSave(const EspCfg& e) {
    [[NSUserDefaults standardUserDefaults] setObject:[NSData dataWithBytes:&e length:sizeof(EspCfg)] forKey:ESP_CFG_KEY];
}
inline void EspLoad(EspCfg& e) {
    NSData* d = [[NSUserDefaults standardUserDefaults] dataForKey:ESP_CFG_KEY];
    if (d && d.length == sizeof(EspCfg)) memcpy(&e, d.bytes, sizeof(EspCfg));   // ขนาดไม่ตรง (แก้ struct) = ใช้ค่าเริ่มต้น
    e.demo = kEspDemo;                                                          // เริ่มเกมใหม่ทุกครั้ง = ใช้ค่า kEspDemo (กันค่า demo เก่าที่บันทึกไว้)
    // เข้าเกมใหม่ทุกครั้ง: ปิดทุกฟังก์ชัน ESP (ค่าสไตล์/สี/ขนาดที่ตั้งไว้ยังอยู่) - เปิดเองจากหน้า ESP
    e.name = e.health = e.box = e.skeleton = e.weapon = e.distance = false;
    e.line = e.arrow = e.viewDir = e.behindWall = e.count = e.radar = false;
    e.chams = false; e.tpp = false; e.spin = false; e.wskin = false;
    e.aim.on = false;
    // one-time: the AIM button is gone and "while firing" is the new default activation
    NSUserDefaults* ud = [NSUserDefaults standardUserDefaults];
    if (![ud boolForKey:@"arss.fireMode.v1"]) { e.aim.mode = 1; [ud setBool:YES forKey:@"arss.fireMode.v1"]; }
    if (e.aim.mode != 0) e.aim.mode = 1;
}
inline EspCfg& E() {
    static EspCfg e; static bool init = false;
    if (!init) { init = true; EspLoad(e); }
    return e;
}

// ชุดสำเร็จรูป: 0 เรียบง่าย / 1 สมดุล (ค่าเริ่มต้น) / 2 ครบ   (คงสีที่เลือกไว้)
inline void EspApplyPreset(EspCfg& e, int p) {
    EspCfg d; d.preset = p; d.color = e.color; d.demo = e.demo; d.dbgOn = e.dbgOn; d.dbgScreen = e.dbgScreen; d.readGame = e.readGame;
    d.chams = e.chams; d.chamsMode = e.chamsMode; d.tpp = e.tpp; d.spin = e.spin; d.spinSpeed = e.spinSpeed;
    d.wskin = e.wskin; d.wskinId = e.wskinId; d.wskinTarget = e.wskinTarget; d.wskinMode = e.wskinMode;
    d.aim = e.aim;
    if (p == 0) {
        d.name = false; d.distance = false; d.arrow = true; d.radar = false; d.count = false;
        d.boxStyle = 1; d.thick = 1.1f; d.labelMax = 4.f; d.opacity = 0.85f;
    } else if (p == 2) {
        d.skeleton = true; d.weapon = true; d.line = true;
        d.boxStyle = 0; d.labelMax = 12.f; d.opacity = 1.0f;
    }
    e = d;
}

inline int g_skInfoWid = 0, g_skInfoAid = 0;     // สกินอาวุธ: WeaponID / WeaponAvatarID ของอาวุธที่ถืออยู่ (เติมโดย EspChams::WeaponSkin)

inline void PageEsp(float avail) {
    EspCfg& e = E();
    const char* preItems[3]  = { Tr(O_P_MIN), Tr(O_P_BAL), Tr(O_P_FULL) };
    const char* boxItems[3]  = { Tr(O_FULL), Tr(O_CORNER), Tr(O_ROUND) };
    const char* colItems[5]  = { Tr(C_VIOLET), Tr(C_CYAN), Tr(C_MINT), Tr(C_ROSE), Tr(C_WHITE) };
    const char* lineItems[3] = { Tr(O_TOP), Tr(O_CENTER), Tr(O_BOTTOM) };
    const char* sideItems[2] = { Tr(O_LEFT), Tr(O_RIGHT) };
    const char* chamsItems[2] = { Tr(O_CH_ENEMY), Tr(O_CH_BOTH) };
        const char* rposItems[4] = { Tr(O_TL), Tr(O_TR), Tr(O_BL), Tr(O_BR) };
    TwoCols(avail,
        [&](float w) {
            BeginPanel(Tr(P_E_PRESET), w);
            if (ComboRow(Tr(E_PRESET), &e.preset, preItems, 3)) EspApplyPreset(e, e.preset);
            if (ActionButton(Tr(E_RESET), ImVec2(-1, U(32.f)))) EspApplyPreset(e, 1);
            EndPanel();

            BeginPanel(Tr(P_E_FEAT), w);
            Check(Tr(E_NAME), &e.name);
            Check(Tr(E_HEALTH), &e.health);
            Check(Tr(E_BOX), &e.box);
            Check(Tr(E_SKELETON), &e.skeleton);
            Check(Tr(E_WEAPON), &e.weapon);
            Check(Tr(E_DIST), &e.distance);
            Check(Tr(E_CHAMS), &e.chams);
            if (e.chams) ComboRow(Tr(E_CHAMSMODE), &e.chamsMode, chamsItems, 2);
            EndPanel();



            BeginPanel(Tr(P_E_RADAR), w);
            Check(Tr(E_RADAR), &e.radar);
            if (e.radar) {
                ComboRow(Tr(E_RPOS), &e.radarPos, rposItems, 4);
                SliderRow(Tr(E_RSIZE), &e.radarSize, 0.6f, 1.4f, "%.1fx");
                SliderRow(Tr(E_RRANGE), &e.radarRange, 50.f, 300.f, "%.0fm");
            }
            EndPanel();
        },
        [&](float w) {
            BeginPanel(Tr(P_E_TRACK), w);
            Check(Tr(E_LINE), &e.line);
            Check(Tr(E_ARROW), &e.arrow);
            Check(Tr(E_VIEW), &e.viewDir);
            Check(Tr(E_WALL), &e.behindWall);
            Check(Tr(E_VISCOL), &e.visColor);
            Check(Tr(E_COUNT), &e.count);
            EndPanel();

            BeginPanel(Tr(P_E_STYLE), w);
            ComboRow(Tr(E_BOXSTYLE), &e.boxStyle, boxItems, 3);
            ComboRow(Tr(E_COLOR), &e.color, colItems, 5);
            if (e.health) ComboRow(Tr(E_HPSIDE), &e.healthSide, sideItems, 2);
            if (e.line)   ComboRow(Tr(E_LINEPOS), &e.linePos, lineItems, 3);
            SliderRow(Tr(E_THICK), &e.thick, 0.8f, 2.4f, "%.1f");
            SliderRow(Tr(E_OPACITY), &e.opacity, 0.3f, 1.f, "%.2f");
            if (e.box && e.boxStyle == 1) SliderRow(Tr(E_CORNER), &e.cornerLen, 0.15f, 0.50f, "%.2f");
            if (e.skeleton) SliderRow(Tr(E_SKELA), &e.skelAlpha, 0.3f, 1.f, "%.2f");
            Check(Tr(E_SHADOW), &e.shadow);
            EndPanel();

            BeginPanel(Tr(P_E_TEXT), w);
            SliderRow(Tr(E_TSIZE), &e.textSize, 0.6f, 1.2f, "%.2f");
            SliderRow(Tr(E_TMAX), &e.labelMax, 1.f, 20.f, "%.0f");
            Check(Tr(E_TBG), &e.textBg);
            EndPanel();

            BeginPanel(Tr(P_E_RANGE), w);
            SliderRow(Tr(E_MAXD), &e.maxDist, 50.f, 500.f, "%.0fm");
            Check(Tr(E_FADE), &e.fade);
            if (e.behindWall) SliderRow(Tr(E_HIDDIM), &e.hiddenDim, 0.2f, 1.f, "%.2f");
            EndPanel();
        });

    // บันทึกอัตโนมัติเมื่อมีการเปลี่ยนค่า
    static EspCfg last; static bool lastInit = false;
    if (!lastInit) { memcpy(&last, &e, sizeof(EspCfg)); lastInit = true; }
    if (memcmp(&last, &e, sizeof(EspCfg)) != 0) { memcpy(&last, &e, sizeof(EspCfg)); EspSave(e); }
}

// ---------------- MOD SKIN tab:  left = weapon skin,  right = camera / model mods ----------------
inline void PageSkin(float avail) {
    EspCfg& e = E();
    const char* wskinModeItems[2] = { Tr(O_WS_MARK), Tr(O_WS_PUTON) };
    TwoCols(avail,
        [&](float w) {
            BeginPanel(Tr(P_E_WSKIN), w);
            Check(Tr(E_WSKIN), &e.wskin);
            if (e.wskin) {
                char b[64];
                snprintf(b, sizeof(b), "%d / %d", g_skInfoWid, g_skInfoAid);
                InfoRow(Tr(E_WSKIN_INFO), b, kStatus);
                snprintf(b, sizeof(b), "%d", e.wskinId);
                InfoRow(Tr(E_WSKIN_ID), e.wskinId > 0 ? b : Tr(E_WSKIN_OFF), kOK);
                const float bw = (ImGui::GetContentRegionAvail().x - ImGui::GetStyle().ItemSpacing.x * 2.f) / 3.f;
                static const int step[6] = { -100, -10, -1, 1, 10, 100 };
                static const char* const lab[6] = { "-100", "-10", "-1", "+1", "+10", "+100" };
                for (int r = 0; r < 2; r++) {
                    for (int c = 0; c < 3; c++) {
                        const int k = r * 3 + c;
                        if (c) ImGui::SameLine();
                        if (ActionButton(lab[k], ImVec2(bw, U(30.f)))) { e.wskinId += step[k]; if (e.wskinId < 0) e.wskinId = 0; if (e.wskinId > 99999999) e.wskinId = 99999999; }
                    }
                }
                if (ActionButton(Tr(E_WSKIN_USEMINE), ImVec2(-1, U(30.f)))) e.wskinId = g_skInfoAid;
                if (ActionButton(Tr(E_WSKIN_LOCK), ImVec2(-1, U(30.f)))) e.wskinTarget = e.wskinTarget > 0 ? 0 : g_skInfoWid;
                snprintf(b, sizeof(b), "%d", e.wskinTarget);
                InfoRow(Tr(E_WSKIN_TARGET), e.wskinTarget > 0 ? b : Tr(E_WSKIN_ALL), kMuted);
                ComboRow(Tr(E_WSKIN_MODE), &e.wskinMode, wskinModeItems, 2);
                NoteText(Tr(E_WSKIN_NOTE));
            }
            EndPanel();
        },
        [&](float w) {
            BeginPanel(Tr(P_E_CAM), w);
            Check(Tr(E_TPP), &e.tpp);
            Check(Tr(E_SPIN), &e.spin);
            if (e.spin) SliderRow(Tr(E_SPINSPD), &e.spinSpeed, 90.f, 1080.f, "%.0f");
            EndPanel();
        });

    // auto-save when something changed (same pattern as PageEsp)
    static EspCfg last; static bool lastInit = false;
    if (!lastInit) { memcpy(&last, &e, sizeof(EspCfg)); lastInit = true; }
    if (memcmp(&last, &e, sizeof(EspCfg)) != 0) { memcpy(&last, &e, sizeof(EspCfg)); EspSave(e); }
}

// ------------------------------------------------------------
//  B) GAME DATA  -  CodeV 1.26.0 (Unreal Engine 4.26)   Offset / Pointer / Class / Field
// ------------------------------------------------------------
namespace GameData {

    // ที่มา: MobileDumper-7  com.tencent.tmgp.codev v1.26.0  (Unreal Engine 4.26.1, arm64)  dump 2026-12-16
    //   ค่า RVA = (module offset ใน dump) - 0x100000000  ->  ที่อยู่จริง = Base() + RVA   (Base = mach_header ของ CodeV, เปลี่ยนตาม ASLR)
    //   field offset ทั้งหมดมาจาก Dumpspace/ClassesInfo.json ของ dump เดียวกัน (ใช้ได้กับ build 1.26.0 เท่านั้น)
    //   GWorld ใน dump = 0 (ไม่พบ static) -> ใช้ GEngine -> GameViewport -> World แทน (dump ก็แนะนำทางนี้)
    inline bool kModuleFallbackMain = true;          // true = ถ้าไม่เจอโมดูลตามชื่อ ใช้ executable หลักแทน
    inline const char* kModule = "CodeV";            // executable: CodeV.app/CodeV

    // ---- หา base ของโมดูลอัตโนมัติทุกครั้งที่เปิดเกม (dyld) ----
    inline char g_baseImage[200] = "";               // path ของโมดูลที่ใช้เป็น base (ไว้ดูใน DEBUG)
    inline uintptr_t FindModuleBase(const char* name) {
        uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char* path = _dyld_get_image_name(i);
            const char* bn = path ? strrchr(path, '/') : nullptr; bn = bn ? bn + 1 : path;     // compare the file name only: "CodeV.app/Frameworks/x.dylib" must not match
            if (bn && strcmp(bn, name) == 0) { strlcpy(g_baseImage, path, sizeof(g_baseImage)); return (uintptr_t)_dyld_get_image_header(i); }
        }
        return 0;
    }
    inline uintptr_t Base() {
        static uintptr_t b = 0;
        if (b) return b;
        b = FindModuleBase(kModule);
        if (!b && _dyld_image_count() > 0)
            if (kModuleFallbackMain) {
                b = (uintptr_t)_dyld_get_image_header(0);
                const char* nm = _dyld_get_image_name(0);
                snprintf(g_baseImage, sizeof(g_baseImage), "%s  (fallback: main executable)", nm ? nm : "?");
            }
        return b;
    }
    inline uintptr_t A(uintptr_t rva) { uintptr_t b = Base(); return b ? b + rva : 0; }

    struct Off {
        // ===== 1) static (RVA จาก Base) ======================================
        uintptr_t GEngine      = 0xA140AB8;  // UEngine* GEngine   (dump: 0x10A140AB8)
        uintptr_t GObjects     = 0xA09E200;  // FChunkedFixedUObjectArray (dump: 0x10A09E200)  - ไม่ได้ใช้ใน ESP
        uintptr_t GNames       = 0x9E9F240;  // FNamePool (dump: 0x109E9F240)                  - ไม่ได้ใช้ใน ESP
        uintptr_t ProcessEvent = 0x4760DF4;  // UObject::ProcessEvent, vtable index 68         - ไม่ได้ใช้ใน ESP

        // ===== 2) engine -> world -> controller -> camera ====================
        uintptr_t Eng_GameViewport  = 0x7D8;   // UEngine::GameViewport
        uintptr_t GVC_World         = 0x70;    // UGameViewportClient::World
        uintptr_t GVC_GameInstance  = 0x78;    // UGameViewportClient::GameInstance
        uintptr_t World_Level       = 0x30;    // UWorld::PersistentLevel
        uintptr_t World_GameInst    = 0x220;   // UWorld::OwningGameInstance (สำรอง)
        uintptr_t Level_Actors      = 0x98;    // ULevel::Actors  TArray<AActor*>  (Data +0, Num +8)  (จาก log ของ dumper)
        uintptr_t GI_LocalPlayers   = 0x38;    // UGameInstance::LocalPlayers  TArray
        uintptr_t LP_Controller     = 0x30;    // UPlayer::PlayerController
        uintptr_t PC_AckPawn        = 0x348;   // APlayerController::AcknowledgedPawn  (ตัวละครของเรา)
        uintptr_t PC_CameraMgr      = 0x360;   // APlayerController::PlayerCameraManager
        uintptr_t AC_ControlRotation = 0x330;  // AController::ControlRotation (FRotator: Pitch +0, Yaw +4, Roll +8)  dump: CppSDK/SDK/Engine_classes.hpp  (AIMBOT writes here)
        uintptr_t PCM_CameraCache   = 0x1BD0;  // APlayerCameraManager::CameraCachePrivate  (FCameraCacheEntry)
        uintptr_t CC_POV            = 0x10;    // FCameraCacheEntry::POV  (FMinimalViewInfo)
        uintptr_t POV_Location      = 0x0;     // FVector
        uintptr_t POV_Rotation      = 0x18;    // FRotator (Pitch, Yaw, Roll องศา)
        uintptr_t POV_FOV           = 0x24;    // float (องศา, แนวนอน)
        uintptr_t CC_TimeStamp      = 0x0;     // FCameraCacheEntry::TimeStamp (float) = World->TimeSeconds of the last camera update (time reference for the wall check)

        // ===== 3) UObject / AActor / Character ==============================
        uintptr_t U_Class           = 0x10;    // UObject::ClassPrivate
        uintptr_t A_RootComp        = 0x198;   // AActor::RootComponent
        uintptr_t SC_RelLocation    = 0x134;   // USceneComponent::RelativeLocation  (FVector, cm)
        uintptr_t SC_RelRotation    = 0x140;   // USceneComponent::RelativeRotation  (FRotator)  (ต่อจาก RelativeLocation พอดี)
        uintptr_t Pawn_PlayerState  = 0x2E8;   // APawn::PlayerState
        uintptr_t Char_Capsule      = 0x338;   // ACharacter::CapsuleComponent
        uintptr_t Cap_HalfHeight    = 0x538;   // UCapsuleComponent::CapsuleHalfHeight (cm)
        uintptr_t Char_Mesh         = 0x328;   // ACharacter::Mesh
        uintptr_t U_Name            = 0x18;    // UObject::NamePrivate (FName: ComparisonIndex int32, Number int32)
        uintptr_t SC_AttachParent   = 0xD8;    // USceneComponent::AttachParent
        uintptr_t SC_RelScale       = 0x14C;   // USceneComponent::RelativeScale3D (ต่อจาก RelativeRotation)
        uintptr_t SMC_SkeletalMesh  = 0x558;   // USkinnedMeshComponent::SkeletalMesh
        uintptr_t SMC_ScanFrom      = 0x560;   // ช่วงที่สแกนหา TArray<FTransform> (ComponentSpaceTransformsArray) ใน mesh component
        uintptr_t SMC_ScanSize      = 0x3C0;   //   0x560 .. 0x920  (รวม CachedComponentSpaceTransforms 0x830)
        uintptr_t SKM_ScanFrom      = 0x28;    // USkeletalMesh: สแกนหา RefSkeleton (TArray<FMeshBoneInfo>) ในช่วงนี้
        uintptr_t SKM_ScanSize      = 0x3A0;
        uintptr_t FTransform_Size   = 0x30;    // sizeof(FTransform) UE4.26 = 48,  Translation อยู่ที่ +0x10
        uintptr_t FTransform_Trans  = 0x10;
        uintptr_t SMC_LastRender    = 0;       // UPrimitiveComponent::LastRenderTime inside a mesh component. 0 = find it automatically (EspVis::Calibrate). Put the real offset here to skip calibration.

        // ===== 4) ASGBaseCharacter (ผู้เล่น + บอท)  =========================
        uintptr_t SG_ASC            = 0x6E8;   // ASGAbilityCharacter::AbilitySystemComponent (USGASComponent)
        uintptr_t SG_CampRelation   = 0x918;   // ASGBaseCharacter::LocalCampRelation  ESGCampRelation: 0 ?  1 enemy  2 neutral  3 teammate  4 self
        uintptr_t SG_CampID         = 0x16E8;   // ASGBaseCharacter::CampID (int32)
        uintptr_t SG_CurWeapon      = 0x1540;  // ASGBaseCharacter::CachedCurWeapon (ASGBaseWeapon*)
        uintptr_t BW_WeaponID       = 0x424;   // ASGBaseWeapon::WeaponID (int32)
        uintptr_t BW_WeaponAvatarID = 0x428;   // ASGBaseWeapon::WeaponAvatarID (int32, Net)  = ID สกินอาวุธ
        uintptr_t BW_AvatarComp     = 0x610;   // ASGBaseWeapon::AvatarComp (USGWeaponAvatarComponent*)
        uintptr_t AC_AvatarDirty    = 0x9D8;   // USGBaseAvatarComponent::bAvatarDataDirty (bool)
        uintptr_t SG_MasterMesh     = 0xE28;   // ASGBaseCharacter::MasterCoreMeshComp
        uintptr_t SG_TPPMesh        = 0xE38;   // ASGBaseCharacter::TPPCoreMeshComp
        uintptr_t ASC_AttrBasic     = 0x2110;  // USGASComponent::AttributeBasic (USGAttributeBasic)
        uintptr_t AB_Health         = 0xD8;    // USGAttributeBasic::Health      (FSGBaseAttributeData)
        uintptr_t AB_MaxHealth      = 0x170;   // USGAttributeBasic::MaxHealth   (FGameplayAttributeData)
        uintptr_t Attr_Current      = 0x14;    // FGameplayAttributeData::CurrentValue  (BaseValue = +0x10)
        uint8_t   Rel_Enemy = 1, Rel_Neutral = 2, Rel_Team = 3, Rel_Self = 4;

        // ===== 5) PlayerState (ชื่อ) ========================================
        uintptr_t PS_NamePrivate    = 0x3A0;   // APlayerState::PlayerNamePrivate (FString)
        uintptr_t CVPS_DisplayName  = 0x818;   // ACVPlayerState::PlayerDisplayNamePrivate (FString)

        // ===== FNamePool (จาก CppSDK/SDK/Basic.cpp ของ dump เดียวกัน - ชื่อไม่ได้เข้ารหัสยกเว้นตัวชี้) ==========
        //   pool = *(DecNames)  โดย DecNames = ประกอบจาก 8 ไบต์ที่ (GNames + off[i]) เมื่อ off[] = 8 x uint32 ที่ GNames+128
        uintptr_t NP_Blocks         = 0xD0;    // FNamePool::Blocks (อาร์เรย์ตัวชี้ block)
        uintptr_t NP_MaxChunk       = 0xC8;    // MaxChunkIndex (int32)
        uintptr_t NP_Key            = 0x100D0; // *(uint64*)(pool + 0x10000 + 0xD0) = คีย์ XOR ของ block 0 เท่านั้น

        // ===== 5b) weapon state: REAL fields from the dump (CppSDK/SDK/CodeV_classes.hpp) ==============
        uintptr_t CV_WeaponPack     = 0x1888;  // ACVPlayerCharacter::WeaponPackComp (UCVWeaponPackComponent*)
        uintptr_t WPC_WeaponMap     = 0x390;   // UCVWeaponPackComponent::WeaponMap  TMap<uint8, UCVWeaponWrapper*>  (TSparseArray: Data +0, ArrayNum +8, AllocationFlags +0x10; element = 24 bytes: key +0, value ptr +8)
        uintptr_t WW_SlotID         = 0x41;    // UCVWeaponWrapper::SlotID (uint8)  = map key
        uintptr_t WW_WeaponID       = 0x44;    // UCVWeaponWrapper::WeaponID (int32)
        uintptr_t WW_IsShootWeapon  = 0x49;    // UCVWeaponWrapper::bIsShootWeapon
        uintptr_t WW_IsFire         = 0x58;    // UCVWeaponWrapper::bIsFire
        uintptr_t WW_IsScopeFire    = 0x59;    // UCVWeaponWrapper::bIsScopeFire
        uintptr_t WW_BulletInClip   = 0x68;    // UCVWeaponWrapper::BulletInClip (int32)

        // ===== ไม่มีใน dump (ไม่ใช่ UPROPERTY) =============================
        // - USceneComponent::ComponentToWorld (ตำแหน่งโลกจริง) -> ใช้ RelativeLocation ของ RootComponent แทน
        //   (ตัวละครมี Capsule เป็น root และไม่ได้ attach ที่ไหน = ค่าเดียวกับตำแหน่งโลก; ถ้าอยู่บนยาน/แพลตฟอร์มที่เคลื่อนที่จะเพี้ยน)
        // - RefSkeleton (รายชื่อกระดูก) และ ComponentSpaceTransformsArray -> หาตอนรันโดยสแกนหน่วยความจำ (ดู EspBuildBoneMap / EspDiscoverBones)
        // - ชื่ออาวุธ -> ใช้ชื่อ class ของ CachedCurWeapon (ผ่าน FNamePool)
    };
    inline Off& O() { static Off o; return o; }
}

// ------------------------------------------------------------
//  C) DATA CONTRACT  (ส่วนวาดอ่านจากตรงนี้ที่เดียว)
// ------------------------------------------------------------
enum { ESP_MAX_ENTS = 32, ESP_BONES = 14 };

//  bone: 0 head 1 neck 2 chest 3 pelvis | 4 L-shoulder 5 L-elbow 6 L-hand | 7 R-shoulder 8 R-elbow 9 R-hand
//        10 L-knee 11 L-foot | 12 R-knee 13 R-foot
struct EspEntity {
    uintptr_t id = 0;                    // ตัวชี้ actor (ใช้ล็อกเป้า aimbot ข้ามเฟรม)
    char   name[24]   = "";
    char   weapon[20] = "";
    float  hp = 100.f, maxHp = 100.f;
    float  dist = 0.f;                   // เมตร
    bool   onScreen = true;
    bool   visKnown = false;             // true = visible was measured (EspVis ready)
    bool   visible  = true;              // false = หลังกำแพง
    bool   isTeam   = false;             // true = ไม่วาด
    ImVec2 head = ImVec2(0, 0);          // จอ: จุดบนสุดของกรอบ
    ImVec2 feet = ImVec2(0, 0);          // จอ: จุดล่างสุดของกรอบ
    bool   hasBones = false;             // false = สร้างกระดูกจำลองจากกรอบ
    ImVec2 bone[ESP_BONES];
    ImVec2 rel = ImVec2(0, 0);           // เรดาร์: (ขวา, หน้า) เมตร เทียบกับเรา
    float  yaw = 0.f;                    // องศา (0 = ขึ้นบนเรดาร์)
};
struct EspFrame {
    EspEntity ents[ESP_MAX_ENTS];
    int count = 0;
};

// กระดูกจำลองจากกรอบ (ใช้เมื่อ hasBones = false)
inline void EspBonesFromBox(EspEntity& en) {
    float h = en.feet.y - en.head.y, cx = en.feet.x, y = en.head.y;
    auto P = [&](float dx, float fy) { return ImVec2(cx + dx * h, y + fy * h); };
    en.bone[0] = P(0, .06f);  en.bone[1] = P(0, .15f);  en.bone[2] = P(0, .30f);  en.bone[3] = P(0, .52f);
    en.bone[4] = P(-.10f, .19f); en.bone[5] = P(-.14f, .34f); en.bone[6] = P(-.12f, .47f);
    en.bone[7] = P( .10f, .19f); en.bone[8] = P( .14f, .34f); en.bone[9] = P( .12f, .47f);
    en.bone[10] = P(-.06f, .74f); en.bone[11] = P(-.07f, .98f);
    en.bone[12] = P( .06f, .74f); en.bone[13] = P( .07f, .98f);
}

// ---- helper: อ่านหน่วยความจำอย่างปลอดภัย + เรียกเมธอดของเกม --------------------
struct EspV3 { float x, y, z; };

namespace EspMem {
    inline bool EspFin(float x) { return x - x == 0.f; }          // false ถ้าเป็น NaN / Inf
    // vm_read_overwrite = ที่อยู่เสียไม่ crash (คืน false)
    inline int g_lastKr = 0;            // kern_return ล่าสุดที่ vm_read_overwrite ล้มเหลว (ดูใน DEBUG)
    inline long long g_rdFail = 0, g_rdViaRegion = 0;
    inline bool Rd(uintptr_t a, void* out, size_t n) {
        if (a < 0x10000 || a >= 0x0001000000000000ull) return false;
        vm_size_t got = 0;
        kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n, (vm_address_t)out, &got);
        if (kr == KERN_SUCCESS && got == n) return true;
        g_lastKr = (int)kr;
        // สำรอง: ถ้า vm_read_overwrite ใช้ไม่ได้ในสภาพแวดล้อมนี้ ให้เช็คสิทธิ์ของ region ก่อน แล้วค่อยคัดลอกตรง ๆ (ไม่ crash)
        vm_address_t ra = (vm_address_t)a; vm_size_t rs = 0;
        vm_region_basic_info_data_64_t info; mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t objn = MACH_PORT_NULL;
        if (vm_region_64(mach_task_self(), &ra, &rs, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &objn) == KERN_SUCCESS
            && ra <= (vm_address_t)a && (uintptr_t)a + n <= (uintptr_t)ra + rs && (info.protection & VM_PROT_READ)) {
            memcpy(out, (const void*)a, n);
            g_rdViaRegion++;
            return true;
        }
        g_rdFail++;
        return false;
    }
    template <class T> inline T Get(uintptr_t a, T def = T()) { T v = def; return Rd(a, &v, sizeof(T)) ? v : def; }
    inline uintptr_t Ptr(uintptr_t a) { return Get<uintptr_t>(a, 0); }

    // FString (UE4) = TArray<TCHAR>: Data(ptr) +0, Num(int32, รวม null) +8, TCHAR = UTF-16  -> UTF-8
    inline void FStr(uintptr_t fs, char* out, size_t cap) {
        out[0] = 0;
        if (!fs || cap < 2) return;
        uintptr_t data = Ptr(fs);
        int num = Get<int>(fs + 8, 0);
        if (!data || num <= 1) return;
        int len = num - 1;
        if (len > 48) len = 48;
        uint16_t w[48];
        if (!Rd(data, w, (size_t)len * 2)) return;
        size_t o = 0;
        for (int i = 0; i < len; i++) {
            uint32_t c = w[i];
            if (c >= 0xD800 && c <= 0xDBFF && i + 1 < len && w[i + 1] >= 0xDC00 && w[i + 1] <= 0xDFFF) {
                c = 0x10000 + ((c - 0xD800) << 10) + (w[i + 1] - 0xDC00); i++;
            }
            if (c < 0x20) continue;
            if (c >= 0xD800 && c <= 0xDFFF) continue;     // lone surrogate = invalid UTF-8 (made stringWithUTF8String return nil)
            if (c < 0x80)       { if (o + 1 >= cap) break; out[o++] = (char)c; }
            else if (c < 0x800) { if (o + 2 >= cap) break; out[o++] = (char)(0xC0 | (c >> 6)); out[o++] = (char)(0x80 | (c & 0x3F)); }
            else if (c < 0x10000){ if (o + 3 >= cap) break; out[o++] = (char)(0xE0 | (c >> 12)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
            else                { if (o + 4 >= cap) break; out[o++] = (char)(0xF0 | (c >> 18)); out[o++] = (char)(0x80 | ((c >> 12) & 0x3F)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
        }
        out[o] = 0;
    }

    // Unreal: x = หน้า, y = ขวา, z = บน (หน่วย cm).  cam/rot = {x,y,z} / {pitch,yaw,roll} องศา, fov = แนวนอน (องศา)
    // คืน (screenX, screenY, depth) ในพิกเซล W x H (จุดเริ่มซ้ายบน);  depth <= 0 = อยู่หลังกล้อง
    inline EspV3 W2S(const float cam[3], const float rot[3], float fovDeg, float W, float H, EspV3 p) {
        const float D2R = 0.01745329252f;
        const float sp = sinf(rot[0] * D2R), cp = cosf(rot[0] * D2R);
        const float sy = sinf(rot[1] * D2R), cy = cosf(rot[1] * D2R);
        const float sr = sinf(rot[2] * D2R), cr = cosf(rot[2] * D2R);
        const EspV3 ax{ cp * cy, cp * sy, sp };                                    // forward
        const EspV3 ay{ sr * sp * cy - cr * sy, sr * sp * sy + cr * cy, -sr * cp }; // right
        const EspV3 az{ -(cr * sp * cy + sr * sy), cy * sr - cr * sp * sy, cr * cp }; // up
        const float dx = p.x - cam[0], dy = p.y - cam[1], dz = p.z - cam[2];
        const float tx = dx * ay.x + dy * ay.y + dz * ay.z;
        const float ty = dx * az.x + dy * az.y + dz * az.z;
        const float tz = dx * ax.x + dy * ax.y + dz * ax.z;
        if (tz < 1.f) return EspV3{ 0, 0, -1 };
        const float fl = (W * 0.5f) / tanf(fovDeg * 0.5f * D2R);
        return EspV3{ W * 0.5f + tx * fl / tz, H * 0.5f - ty * fl / tz, tz };
    }
}

// ============================================================
//  DEBUG  (เปิดดูได้ที่ SETTINGS > DEBUG)
//   - สถานะทุกขั้นของ EspFetch + ตัวนับ + ตรวจ chain ของ engine ตอนรัน
//   - log ย้อนหลัง 48 บรรทัด / คัดลอกหรือบันทึกรายงานส่งต่อได้
//   - "รอยเท้า" (breadcrumb) เขียนลงไฟล์ mmap ทุกขั้น -> ถ้าเกม crash เปิดรอบหน้าจะเห็นว่าตายตรงไหน
// ============================================================
enum EspStage { ES_NOTRUN = 0, ES_OK, ES_NOBASE, ES_NOME, ES_NOCLASS, ES_NOCAM, ES_BADSCREEN, ES_NOPLAYERS, ES_FILTERED, ES_COUNT };
inline const char* EspStageName(int s) {
    static const char* n[ES_COUNT] = {
        "not run yet",
        "OK - reading game data",
        "no module base (check GameData::kModule)",
        "no PlayerController (GEngine->GameViewport->GameInstance->LocalPlayers[0]) - still loading, or wrong offsets",
        "no World/PersistentLevel (still loading, or wrong GEngine/GameViewport offsets)",
        "PlayerCameraManager = null",
        "bad camera data (FOV / screen size)",
        "no characters found in the level's actor list",
        "characters found but none can be drawn" };
    return (s >= 0 && s < ES_COUNT) ? n[s] : "?";
}

struct EspDbg {
    int stage = ES_NOTRUN;
    long long frames = 0, okFrames = 0;
    uintptr_t me = 0, cls = 0, cam = 0, eng = 0, view = 0, world = 0, level = 0, pc = 0, actors = 0;   // cam = PlayerCameraManager
    int actorCount = -1, pw = 0, ph = 0;
    int scanned = 0, cached = 0, drawn = 0;
    int sSkipClass = 0, sSkipHash = 0, sSkipNull = 0;                 // ผลสแกนล่าสุด
    int fStale = 0, fLocal = 0, fDead = 0, fZero = 0, fTeam = 0, fOff = 0;   // ผลเฟรมล่าสุด
    double fetchMs = 0, scanMs = 0, lastScanAt = 0;
    float myPos[3] = {0, 0, 0}, myYaw = 0, myHp = 0, myMaxHp = 0;
    float camPos[3] = {0, 0, 0}, camRot[3] = {0, 0, 0}, camFov = 0.f;   // POV ของกล้อง
    float myToCam = -1.f;                                             // ระยะ (เมตร) จากตัวละครเรา ถึงกล้อง: ควรอยู่ราว 0-8 ม. ถ้าไกลมาก = ตำแหน่ง/offset ผิด
    long long myTeam = 0;                                             // CampID ของเรา
    char myName[24] = "";
    bool machOk = false;
    bool namesOk = false;                                             // FNamePool อ่านได้
    int  bonesReal = 0, bonesWant = 0, bmReady = 0;                   // กระดูกจริงที่ใช้ได้ / ตัวละครที่ขอใช้ / จำนวน skeleton ที่แมปชื่อสำเร็จ
    unsigned long textSize = 0;                                       // ขนาด __TEXT ของโมดูล (ไว้เช็คว่า RVA อยู่ในช่วงโค้ด)
    bool chain[6] = {false, false, false, false, false, false};       // GEngine / GameViewport / World / Level / PlayerController / CameraManager อ่านได้
    char firstEnt[112] = "";
    int  lastLoggedCached = -1, lastLoggedMismatch = -1;
    double nextStaleLog = 0;
    enum { LOGN = 48, LOGW = 140 };
    char log[LOGN][LOGW];
    int  logHead = 0, logCount = 0;
};
inline EspDbg& D() { static EspDbg d; return d; }

inline void EspLog(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
inline void EspLog(const char* fmt, ...) {
    if (!E().dbgOn) return;
    EspDbg& d = D();
    char b[EspDbg::LOGW - 12];
    va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof(b), fmt, ap); va_end(ap);
    snprintf(d.log[d.logHead], EspDbg::LOGW, "%7.2f %s", ImGui::GetTime(), b);
    d.logHead = (d.logHead + 1) % EspDbg::LOGN;
    if (d.logCount < EspDbg::LOGN) d.logCount++;
}
inline const char* EspLogLine(int i) {          // i = 0 เก่าสุด ... logCount-1 ใหม่สุด
    EspDbg& d = D();
    int start = (d.logHead - d.logCount + EspDbg::LOGN) % EspDbg::LOGN;
    return d.log[(start + i) % EspDbg::LOGN];
}
inline void EspLogClear() { D().logHead = 0; D().logCount = 0; }
inline void EspSetStage(int st) {
    EspDbg& d = D();
    if (d.stage != st) { EspLog("stage: %s", EspStageName(st)); d.stage = st; }
}
inline double EspNowMs() { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1.0e6; }

// ---- FNamePool: ดัชนี FName -> ข้อความ (ใช้หาชื่ออาวุธ / ชื่อกระดูก) ----------------------
namespace EspNames {
    inline uintptr_t g_pool = 0;
    inline uintptr_t g_blk[64] = {0};
    inline uint64_t  g_key = 0;
    inline int       g_maxChunk = -1;
    inline bool      g_ok = false;
    inline double    g_retry = 0;
    inline bool Resolve(int32_t idx, char* out, size_t cap);
    inline bool Init() {
        if (g_ok) return true;
        double now = ImGui::GetTime();
        if (now < g_retry) return false;
        g_retry = now + 3.0;
        using namespace EspMem; GameData::Off& o = GameData::O();
        uintptr_t raw = GameData::A(o.GNames);
        if (!raw) return false;
        uint32_t offs[8];
        if (!Rd(raw + 128, offs, sizeof(offs))) return false;
        uint64_t dec = 0;
        for (int i = 0; i < 8; i++) {
            if (offs[i] > 0x400000) return false;
            dec |= (uint64_t)Get<uint8_t>(raw + offs[i], 0) << (i * 8);
        }
        uintptr_t pool = Ptr((uintptr_t)dec);
        if (!pool) return false;
        g_pool = pool;
        g_key = Get<uint64_t>(pool + o.NP_Key, 0);
        g_maxChunk = Get<int>(pool + o.NP_MaxChunk, -1);
        for (int i = 0; i < 64; i++) g_blk[i] = 0;
        g_ok = true;
        char t[16];
        if (!Resolve(0, t, sizeof(t)) || strcmp(t, "None") != 0) { g_ok = false; g_pool = 0; EspLog("WARN FNamePool check failed (index 0 = \"%s\", expected \"None\")", t); return false; }
        EspLog("FNamePool OK at 0x%lx (maxChunk %d)", (unsigned long)pool, g_maxChunk);
        return true;
    }
    // ข้อความ ASCII ของ FName (ข้ามตัวอักษรที่ไม่ใช่ ASCII)
    inline bool Resolve(int32_t idx, char* out, size_t cap) {
        using namespace EspMem; GameData::Off& o = GameData::O();
        out[0] = 0;
        if (!g_ok || idx < 0 || cap < 2) return false;
        int ci = idx >> 16, in = idx & 0xFFFF;
        if (ci >= 64) return false;
        if (ci > g_maxChunk) { g_maxChunk = Get<int>(g_pool + o.NP_MaxChunk, -1); if (ci > g_maxChunk) return false; }
        if (!g_blk[ci]) {
            uintptr_t b = Ptr(g_pool + o.NP_Blocks + 8 * (uintptr_t)ci);
            if (ci == 0) b ^= (uintptr_t)g_key;
            g_blk[ci] = b;
        }
        uintptr_t blk = g_blk[ci];
        if (!blk) return false;
        uint16_t hdr = 0;
        if (!Rd(blk + (uintptr_t)in * 2, &hdr, 2)) return false;
        int len = hdr >> 6; bool wide = (hdr & 1) != 0;
        if (len <= 0 || len > 255) return false;
        if ((size_t)len > cap - 1) len = (int)cap - 1;
        if (!wide) {
            if (!Rd(blk + (uintptr_t)in * 2 + 2, out, (size_t)len)) { out[0] = 0; return false; }
            out[len] = 0;
        } else {
            uint16_t w[256];
            if (!Rd(blk + (uintptr_t)in * 2 + 2, w, (size_t)len * 2)) return false;
            int o2 = 0;
            for (int i = 0; i < len; i++) if (w[i] >= 0x20 && w[i] < 0x7F) out[o2++] = (char)w[i];
            out[o2] = 0;
        }
        return out[0] != 0;
    }
}

// breadcrumb: เขียนชื่อขั้นตอนล่าสุดลงไฟล์ที่ map เข้าหน่วยความจำ (รอด crash) ----------
namespace EspCrumb {
    inline char* buf = nullptr;                    // 128 ไบต์: [0..111] ข้อความ, [112] index, [120] pointer
    inline char  prev[112] = "";                   // ของรอบก่อน (อ่านตอนเริ่ม)
    inline int   prevIdx = -1;
    inline unsigned long long prevObj = 0;
    inline bool  tried = false;
    inline void Init() {
        if (tried) return;
        tried = true;
        NSString* dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!dir) return;
        NSString* path = [dir stringByAppendingPathComponent:@"ArssEspCrumb.bin"];
        int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT, 0644);
        if (fd < 0) return;
        if (ftruncate(fd, 128) != 0) { close(fd); return; }
        void* m = mmap(nullptr, 128, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        close(fd);
        if (m == MAP_FAILED) return;
        buf = (char*)m;
        memcpy(prev, buf, 111); prev[111] = 0;
        memcpy(&prevIdx, buf + 112, 4);
        memcpy(&prevObj, buf + 120, 8);
        memset(buf, 0, 128);
        strlcpy(buf, "init", 112);
    }
    inline void Set(const char* s, int idx = -1, uintptr_t obj = 0) {
        if (!buf) return;
        strlcpy(buf, s, 112);
        memcpy(buf + 112, &idx, 4);
        unsigned long long o64 = (unsigned long long)obj;
        memcpy(buf + 120, &o64, 8);
    }
    // รอบก่อนจบผิดปกติ? (ไม่ใช่ว่าง และไม่ใช่ "idle")
    inline bool PrevCrashed() { return prev[0] && strcmp(prev, "idle") != 0; }
}

// ปรับตามเกม
inline constexpr float kEspDefaultHalfHeight = 88.f;   // cm  - ใช้เมื่ออ่าน CapsuleHalfHeight ไม่ได้
inline constexpr float kEspRescanSec  = 0.5f;          // สแกนรายชื่อตัวละครใหม่ทุกกี่วินาที
inline constexpr int   kEspMaxActors  = 20000;

// รายชื่อตัวละคร (cache) - สแกน ULevel::Actors แล้วเก็บเฉพาะ actor ที่หน้าตาเป็น ASGBaseCharacter (ผู้เล่น + บอท)
struct EspPlayerCache {
    enum { MAX = 64 };
    uintptr_t obj[MAX]; uintptr_t cls[MAX]; char name[MAX][24]; char weapon[MAX][20]; int n = 0;
    uintptr_t mesh[MAX]; const struct EspBoneMap* bm[MAX]; uint16_t arrOff[MAX][4]; int nArr[MAX];   // กระดูกจริง
    double nextScan = 0;
};

// ---- กระดูกจริง -------------------------------------------------------------------------
//  1) หา RefSkeleton ของ USkeletalMesh: สแกนหา TArray<FMeshBoneInfo{FName,int32 parent}> ที่ bone[0].parent = -1  -> ชื่อกระดูกทุกตัว
//  2) จับคู่ชื่อ -> 14 จุด (หัว/คอ/อก/สะโพก/ไหล่/ศอก/มือ/เข่า/เท้า)
//  3) หา TArray<FTransform> ที่ Num = จำนวนกระดูก ใน mesh component (CachedComponentSpaceTransforms / ComponentSpaceTransformsArray)
//  4) ทุกเฟรม: อ่านตำแหน่งกระดูก (component space) -> โลก (ด้วย RootComponent + ตำแหน่ง/ทิศ mesh) -> W2S;  ตรวจความสมเหตุสมผลของกระดูกหัวก่อน ไม่ผ่าน = ใช้กระดูกจำลองแทน
struct EspBoneMap { uintptr_t skm = 0; int n = 0; int16_t idx[ESP_BONES]; int found = 0; bool ok = false; double retry = 0; };

inline bool EspHas(const char* s, const char* t) { return strstr(s, t) != nullptr; }
inline bool EspEnds(const char* s, const char* t) { size_t a = strlen(s), b = strlen(t); return a >= b && strcmp(s + a - b, t) == 0; }
inline int EspSideOf(const char* n) {          // n = ตัวพิมพ์เล็ก (ยังมีช่องว่าง/ขีด)   1 = ซ้าย, 2 = ขวา
    if (EspEnds(n, "_l") || EspHas(n, "_l_") || EspHas(n, " l ") || EspEnds(n, " l") || EspHas(n, "left") || EspEnds(n, ".l") || EspHas(n, ".l.")) return 1;
    if (EspEnds(n, "_r") || EspHas(n, "_r_") || EspHas(n, " r ") || EspEnds(n, " r") || EspHas(n, "right") || EspEnds(n, ".r") || EspHas(n, ".r.")) return 2;
    return 0;
}
inline bool EspBadBone(const char* n) {
    static const char* bad[] = { "twist", "roll", "corr", "_ik", "ik_", "helper", "attach", "socket", "weapon", "prop", "finger", "thumb", "index",
                                 "middle", "ring", "pinky", "meta", "toe", "ball", "nub", "_end", "ik_", "target", "pole", "root_motion" };
    for (const char* b : bad) if (EspHas(n, b)) return true;
    return false;
}
// names[i] = ชื่อกระดูก i  ->  m.idx[14]
inline void EspMatchBones(EspBoneMap& m, char (*names)[48], int n) {
    int head = -1, neck = -1, spine = -1, pelvis = -1, sh[3] = {-1,-1,-1}, el[3] = {-1,-1,-1}, ha[3] = {-1,-1,-1}, kn[3] = {-1,-1,-1}, ft[3] = {-1,-1,-1};
    for (int i = 0; i < n; i++) {
        char lo[48]; size_t L = 0;
        for (; names[i][L] && L < 47; L++) lo[L] = (char)tolower((unsigned char)names[i][L]);
        lo[L] = 0;
        if (!L || EspBadBone(lo)) continue;
        char c[48]; size_t C = 0;
        for (size_t q = 0; q < L; q++) if (lo[q] != ' ' && lo[q] != '_' && lo[q] != '.' && lo[q] != '-') c[C++] = lo[q];
        c[C] = 0;
        int side = EspSideOf(lo);
        if (head < 0 && (strcmp(c, "head") == 0 || (EspEnds(c, "head") && !EspHas(c, "forehead")))) head = i;
        if (neck < 0 && EspHas(c, "neck")) neck = i;
        if (EspHas(c, "spine")) spine = i;                                   // เอาตัวสุดท้าย = สูงสุด
        if (pelvis < 0 && (EspHas(c, "pelvis") || strcmp(c, "hips") == 0 || strcmp(c, "hip") == 0 || EspEnds(c, "hips"))) pelvis = i;
        if (side) {
            if (sh[side] < 0 && (EspHas(c, "upperarm") || EspHas(c, "uparm"))) sh[side] = i;
            if (el[side] < 0 && (EspHas(c, "lowerarm") || EspHas(c, "forearm"))) el[side] = i;
            if (ha[side] < 0 && EspHas(c, "hand")) ha[side] = i;
            if (kn[side] < 0 && (EspHas(c, "calf") || EspHas(c, "shin") || EspHas(c, "lowerleg"))) kn[side] = i;
            if (ft[side] < 0 && EspHas(c, "foot")) ft[side] = i;
        }
    }
    if (spine < 0) spine = neck;
    int v[ESP_BONES] = { head, neck, spine, pelvis, sh[1], el[1], ha[1], sh[2], el[2], ha[2], kn[1], ft[1], kn[2], ft[2] };
    m.found = 0;
    for (int b = 0; b < ESP_BONES; b++) { m.idx[b] = (int16_t)v[b]; if (v[b] >= 0) m.found++; }
    m.ok = (head >= 0 && pelvis >= 0 && ft[1] >= 0 && ft[2] >= 0 && m.found >= 10);
}

inline void EspBuildBoneMap(EspBoneMap& m, uintptr_t skm, double now) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    m.skm = skm; m.ok = false; m.n = 0; m.retry = now + 10.0;
    for (int b = 0; b < ESP_BONES; b++) m.idx[b] = -1;
    if (!EspNames::Init()) { m.retry = now + 3.0; return; }
    static std::vector<uint8_t> blob; blob.resize(o.SKM_ScanSize);
    if (!Rd(skm + o.SKM_ScanFrom, blob.data(), blob.size())) return;
    for (size_t off = 0; off + 16 <= blob.size(); off += 8) {
        uintptr_t ptr = *(const uintptr_t*)(blob.data() + off);
        int num = *(const int*)(blob.data() + off + 8), mx = *(const int*)(blob.data() + off + 12);
        if (!ptr || num < 20 || num > 600 || mx < num || mx > num + 1024) continue;
        int32_t first[3], second[3];
        if (!Rd(ptr, first, 12) || first[2] != -1) continue;                 // bone 0: parent = -1
        if (!Rd(ptr + 12, second, 12) || second[2] < -1 || second[2] > 0) continue;
        char t[48];
        if (!EspNames::Resolve(first[0], t, sizeof(t))) continue;
        static int32_t arr[600 * 3];
        if (!Rd(ptr, arr, (size_t)num * 12)) continue;
        static char names[600][48];
        int ok = 0;
        for (int i = 0; i < num; i++) { if (EspNames::Resolve(arr[i * 3], names[i], 48)) ok++; else names[i][0] = 0; }
        if (ok < num / 2) continue;
        m.n = num;
        EspMatchBones(m, names, num);
        EspLog("skeleton @0x%lx: %d bones (+0x%lx), matched %d/14 %s  [head=%s pelvis=%s]", (unsigned long)skm, num, (unsigned long)(o.SKM_ScanFrom + off), m.found,
               m.ok ? "OK" : "FAILED", m.idx[0] >= 0 ? names[m.idx[0]] : "?", m.idx[3] >= 0 ? names[m.idx[3]] : "?");
        return;
    }
    EspLog("WARN RefSkeleton not found in USkeletalMesh 0x%lx", (unsigned long)skm);
}
inline EspBoneMap* EspBoneMapFor(uintptr_t skm, double now) {
    static EspBoneMap maps[32]; static int next = 0;
    for (int i = 0; i < 32; i++) if (maps[i].skm == skm) {
        if (!maps[i].ok && now >= maps[i].retry) EspBuildBoneMap(maps[i], skm, now);
        return &maps[i];
    }
    EspBoneMap& m = maps[next]; next = (next + 1) % 32;
    m = EspBoneMap();
    EspBuildBoneMap(m, skm, now);
    return &m;
}

// หาอาร์เรย์ FTransform ของ mesh component ที่ Num = จำนวนกระดูก (เก็บ offset ไว้ใน cache)
inline void EspDiscoverBones(EspPlayerCache& c, int k, uintptr_t a, double now) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    c.mesh[k] = 0; c.bm[k] = nullptr; c.nArr[k] = 0;
    const uintptr_t cand[3] = { Ptr(a + o.SG_TPPMesh), Ptr(a + o.SG_MasterMesh), Ptr(a + o.Char_Mesh) };
    static std::vector<uint8_t> blob; blob.resize(o.SMC_ScanSize);
    for (int ci = 0; ci < 3; ci++) {
        uintptr_t mc = cand[ci];
        if (!mc) continue;
        uintptr_t skm = Ptr(mc + o.SMC_SkeletalMesh);
        if (!skm) continue;
        EspBoneMap* bm = EspBoneMapFor(skm, now);
        if (!bm || !bm->ok) continue;
        if (!Rd(mc + o.SMC_ScanFrom, blob.data(), blob.size())) continue;
        int na = 0; uint16_t offs[4];
        for (size_t off = 0; off + 16 <= blob.size() && na < 4; off += 8) {
            uintptr_t ptr = *(const uintptr_t*)(blob.data() + off);
            int num = *(const int*)(blob.data() + off + 8), mx = *(const int*)(blob.data() + off + 12);
            if (!ptr || num != bm->n || mx < num || mx > num + 64) continue;
            float q[8];                                                       // FTransform ของสะโพก: quat(4) + แถวถัดไป
            if (!Rd(ptr + (uintptr_t)bm->idx[3] * o.FTransform_Size, q, 16)) continue;
            float nq = q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3];
            if (!(nq > 0.9f && nq < 1.1f)) continue;                          // ไม่ใช่ quaternion
            offs[na++] = (uint16_t)(o.SMC_ScanFrom + off);
        }
        if (na > 0) { c.mesh[k] = mc; c.bm[k] = bm; c.nArr[k] = na; for (int i = 0; i < na; i++) c.arrOff[k][i] = offs[i]; return; }
    }
}

// กระดูกจริง -> en.bone[] (ตำแหน่งจอ)   คืน false = ใช้ไม่ได้ (ให้ใช้กระดูกจำลอง)
inline bool EspRealBones(const EspPlayerCache& c, int k, uintptr_t root, const float t6[6], float hh,
                         const float camPos[3], const float camRot[3], float fov, float W, float H, EspEntity& en) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    uintptr_t m = c.mesh[k]; const EspBoneMap* bm = c.bm[k];
    if (!m || !bm || c.nArr[k] <= 0) return false;
    if (Ptr(m + o.SC_AttachParent) != root) return false;                    // ต้องติดกับ capsule โดยตรง (สูตรด้านล่างใช้ได้เฉพาะกรณีนี้)
    float mr[9];
    if (!Rd(m + o.SC_RelLocation, mr, sizeof(mr))) return false;             // loc[0..2] rot[3..5] scale[6..8]
    for (int i = 0; i < 9; i++) if (!EspFin(mr[i])) return false;
    float sx = (mr[6] > 0.1f && mr[6] < 10.f) ? mr[6] : 1.f, sy = (mr[7] > 0.1f && mr[7] < 10.f) ? mr[7] : 1.f, sz = (mr[8] > 0.1f && mr[8] < 10.f) ? mr[8] : 1.f;
    const float D2R = 0.01745329252f;
    float ry = t6[4] * D2R, cr = cosf(ry), sr = sinf(ry);
    float ox = t6[0] + mr[0] * cr - mr[1] * sr, oy = t6[1] + mr[0] * sr + mr[1] * cr, oz = t6[2] + mr[2];
    float my = (t6[4] + mr[4]) * D2R, cm = cosf(my), sm = sinf(my);
    auto world = [&](const float p[3]) { float x = p[0] * sx, y = p[1] * sy, z = p[2] * sz; return EspV3{ ox + x * cm - y * sm, oy + x * sm + y * cm, oz + z }; };
    auto bonePos = [&](uintptr_t arr, int idx, float out[3]) {
        return Rd(arr + (uintptr_t)idx * o.FTransform_Size + o.FTransform_Trans, out, 12) && EspFin(out[0]) && EspFin(out[1]) && EspFin(out[2]);
    };
    uintptr_t data = 0;
    for (int a = 0; a < c.nArr[k]; a++) {                                    // เลือกอาร์เรย์ที่กระดูกหัวอยู่เหนือ capsule จริง
        uintptr_t arr = Ptr(m + c.arrOff[k][a]);
        float tr[3];
        if (!arr || !bonePos(arr, bm->idx[0], tr)) continue;
        EspV3 hw = world(tr);
        if (fabsf(hw.x - t6[0]) < 120.f && fabsf(hw.y - t6[1]) < 120.f && hw.z > t6[2] - hh * 0.2f && hw.z < t6[2] + hh * 1.4f) { data = arr; break; }
    }
    if (!data) return false;
    EspBonesFromBox(en);                                                     // จุดที่ไม่มีชื่อตรง ใช้ตำแหน่งจำลอง
    for (int b = 0; b < ESP_BONES; b++) {
        if (bm->idx[b] < 0) continue;
        float tr[3];
        if (!bonePos(data, bm->idx[b], tr)) continue;
        EspV3 sp = W2S(camPos, camRot, fov, W, H, world(tr));
        if (sp.z <= 0.f) continue;
        en.bone[b] = ImVec2(sp.x, sp.y);
    }
    return true;
}

// ชื่ออาวุธจากชื่อ class ของอาวุธที่ถืออยู่ ("BP_Weapon_AK47_C" -> "AK47")
inline void EspWeaponName(uintptr_t a, char* out, size_t cap) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    out[0] = 0;
    uintptr_t w = Ptr(a + o.SG_CurWeapon);
    if (!w) return;
    char raw[64]; raw[0] = 0;
    uintptr_t cls = Ptr(w + o.U_Class);
    if (cls && EspNames::Init()) EspNames::Resolve(Get<int>(cls + o.U_Name, -1), raw, sizeof(raw));
    if (raw[0]) {
        const char* s = raw;
        if (!strncmp(s, "BP_", 3)) s += 3;
        if (!strncmp(s, "Weapon_", 7)) s += 7; else if (!strncmp(s, "WP_", 3)) s += 3;
        size_t L = strlen(s);
        if (L > 2 && s[L - 2] == '_' && s[L - 1] == 'C') L -= 2;
        size_t q = 0;
        for (size_t i = 0; i < L && q + 1 < cap; i++) out[q++] = (s[i] == '_') ? ' ' : s[i];
        out[q] = 0;
    }
    if (!out[0]) { int id = Get<int>(w + o.BW_WeaponID, 0); if (id > 0) snprintf(out, cap, "#%d", id); }
}

// class ที่เคยตรวจแล้ว (ตรวจแค่ครั้งเดียวต่อ class)  - ไม่ใช่ตัวละคร = ตรวจซ้ำทุก 3 วิ (เผื่อ spawn ยังไม่เสร็จ)
struct EspClsSlot { uintptr_t cls = 0; bool isChar = false; double recheck = 0; int tests = 0; bool logged = false; int cnt = 0; uintptr_t rep = 0; };

// why a pawn-like actor is rejected (for the debug log)
inline const char* EspWhyNot(uintptr_t a) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    if (!Ptr(a + o.A_RootComp)) return "no RootComponent";
    uintptr_t cap = Ptr(a + o.Char_Capsule);
    if (!cap) return "no CapsuleComponent";
    float hh = Get<float>(cap + o.Cap_HalfHeight, 0.f);
    if (!(hh > 10.f && hh < 400.f)) return "capsule half height out of range";
    if (Get<uint8_t>(a + o.SG_CampRelation, 255) > 4) return "camp relation > 4";
    uintptr_t asc = Ptr(a + o.SG_ASC);
    if (!asc) return "no ability system (SG_ASC)";
    uintptr_t attr = Ptr(asc + o.ASC_AttrBasic);
    if (!attr) return "no attribute set";
    float mh = Get<float>(attr + o.AB_MaxHealth + o.Attr_Current, -1.f);
    if (!(mh > 0.f && mh < 1.0e6f)) return "max health out of range";
    return "ok";
}
inline bool EspIsSGCharClass(uintptr_t cls) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    for (int depth = 0; cls && depth < 16; depth++) {
        char cn[64];
        if (EspNames::Init() && EspNames::Resolve(Get<int32_t>(cls + o.U_Name, -1), cn, sizeof(cn)) && strcmp(cn, "SGBaseCharacter") == 0) return true;
        cls = Ptr(cls + 0x40);
    }
    return false;
}
inline bool EspLooksLikeCharacter(uintptr_t a) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    if (!Ptr(a + o.A_RootComp)) return false;
    uintptr_t cap = Ptr(a + o.Char_Capsule);
    if (!cap) return false;
    float hh = Get<float>(cap + o.Cap_HalfHeight, 0.f);
    if (!(hh > 10.f && hh < 400.f)) return false;
    if (Get<uint8_t>(a + o.SG_CampRelation, 255) > 4) return false;
    uintptr_t asc = Ptr(a + o.SG_ASC);
    uintptr_t attr = asc ? Ptr(asc + o.ASC_AttrBasic) : 0;
    if (attr) {
        float mh = Get<float>(attr + o.AB_MaxHealth + o.Attr_Current, -1.f);
        if (mh > 0.f && mh < 1.0e6f) return true;
    }
    // other players: the game may not replicate their ability system / attributes to us -> a capsule + skeletal mesh + player state is enough
    return Ptr(a + o.Char_Mesh) != 0 && Ptr(a + o.Pawn_PlayerState) != 0 && asc != 0 && EspIsSGCharClass(Ptr(a + o.U_Class));
}

// ---- auto-discovery: ULevel::Actors offset + list of loaded levels (offsets differ between builds) ----
inline uintptr_t g_actOff = 0;          // ULevel::Actors found at run time (0 = use GameData offset)
inline double    g_actFindAt = 0;       // rate limit for the discovery scan
inline uintptr_t g_lvOff = 0;           // UWorld::Levels offset found at run time

inline bool EspArrOk(uintptr_t data, int num, int mx) {
    return data > 0x100000000ULL && (data & 7) == 0 && num > 0 && num <= mx && mx <= 2000000;
}
// does the TArray at 'arr' look like TArray<AActor*> that contains my pawn or my controller?
inline bool EspArrHas(uintptr_t arr, uintptr_t me, uintptr_t pc) {
    using namespace EspMem;
    uintptr_t data = Ptr(arr); int num = Get<int>(arr + 8, -1), mx = Get<int>(arr + 12, -1);
    if (!EspArrOk(data, num, mx)) return false;
    int n = num < 8192 ? num : 8192;
    static std::vector<uintptr_t> tmp;
    if ((int)tmp.size() < n) tmp.resize(n);
    if (!Rd(data, tmp.data(), (size_t)n * sizeof(uintptr_t))) return false;
    for (int i = 0; i < n; i++) if (tmp[i] && ((me && tmp[i] == me) || (pc && tmp[i] == pc))) return true;
    return false;
}
inline bool EspFindActorsOff(uintptr_t level, uintptr_t me, uintptr_t pc, uintptr_t& off) {
    for (uintptr_t k = 0x28; k < 0x300; k += 8) if (EspArrHas(level + k, me, pc)) { off = k; return true; }
    return false;
}
// UWorld::Levels = TArray<ULevel*> : every element has the same class as PersistentLevel and the array contains it
inline int EspFindLevels(uintptr_t world, uintptr_t level, uintptr_t* out, int maxOut) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    uintptr_t cls = Ptr(level + o.U_Class);
    if (!world || !cls) return 0;
    auto tryAt = [&](uintptr_t k) -> int {
        uintptr_t data = Ptr(world + k); int num = Get<int>(world + k + 8, -1), mx = Get<int>(world + k + 12, -1);
        if (!EspArrOk(data, num, mx) || num > 64) return 0;
        uintptr_t p[64];
        if (!Rd(data, p, (size_t)num * sizeof(uintptr_t))) return 0;
        bool has = false;
        for (int i = 0; i < num; i++) {
            if (!p[i] || Ptr(p[i] + o.U_Class) != cls) return 0;
            if (p[i] == level) has = true;
        }
        if (!has) return 0;
        int n = num < maxOut ? num : maxOut;
        for (int i = 0; i < n; i++) out[i] = p[i];
        return n;
    };
    if (g_lvOff) { int n = tryAt(g_lvOff); if (n) return n; g_lvOff = 0; }
    for (uintptr_t k = 0x30; k < 0x400; k += 8) {
        int n = tryAt(k);
        if (n) { g_lvOff = k; EspLog("SCAN: UWorld::Levels found at +0x%lx (%d levels)", (unsigned long)k, n); return n; }
    }
    return 0;
}

// ---- find every instance of the local pawn's class in GUObjectArray (does not depend on world / level / Actors layout) ----
//   FChunkedFixedUObjectArray (UE4.26): Objects** +0, MaxElements +0x10, NumElements +0x14, MaxChunks +0x18, NumChunks +0x1C ; FUObjectItem = 0x18 bytes, 65536 items per chunk
namespace EspObj {
    using namespace EspMem;
    inline uintptr_t g_arr = 0, g_cls = 0;
    inline double    g_retry = 0, g_pause = 0;
    inline long      g_pos = 0;
    inline int       g_lastLogged = -1;
    inline std::vector<uintptr_t> g_cur, g_list;
    inline bool Init() {
        if (g_arr) return true;
        double now = ImGui::GetTime();
        if (now < g_retry) return false;
        g_retry = now + 5.0;
        GameData::Off& o = GameData::O();
        uintptr_t base = GameData::A(o.GObjects);
        const uintptr_t adds[2] = { 0x0, 0x10 };                 // the dump may point at FUObjectArray or at its ObjObjects member
        for (int t = 0; t < 2; t++) {
            uintptr_t arr = base + adds[t];
            uintptr_t objs = Ptr(arr);
            int maxE = Get<int>(arr + 0x10, -1), num = Get<int>(arr + 0x14, -1), maxC = Get<int>(arr + 0x18, -1), numC = Get<int>(arr + 0x1C, -1);
            if (objs && num > 1000 && num <= maxE && maxE < 8000000 && numC > 0 && numC <= maxC && (long)numC * 65536 >= num) {
                g_arr = arr; EspLog("OBJ: GUObjectArray at base+0x%lx (%d objects)", (unsigned long)adds[t], num); return true;
            }
        }
        EspLog("WARN OBJ: GUObjectArray layout not recognised");
        return false;
    }
    // sweep a few thousand objects per call; g_list = instances of 'cls' from the last complete sweep
    inline void Step(uintptr_t cls, int budget) {
        if (!cls || !Init()) return;
        double now = ImGui::GetTime();
        if (cls != g_cls) { g_cls = cls; g_pos = 0; g_cur.clear(); g_list.clear(); g_lastLogged = -1; }
        if (now < g_pause) return;
        uintptr_t objs = Ptr(g_arr);
        int num = Get<int>(g_arr + 0x14, 0);
        if (!objs || num <= 0) return;
        if (g_pos >= num) {
            g_list.swap(g_cur); g_cur.clear(); g_pos = 0; g_pause = now + 2.0;
            if ((int)g_list.size() != g_lastLogged) { g_lastLogged = (int)g_list.size(); EspLog("OBJ: sweep of %d objects done - %d instances of the player class", num, g_lastLogged); }
            return;
        }
        static uint8_t items[2500 * 0x18];
        int n = budget < 2500 ? budget : 2500;
        long chunk = g_pos >> 16, off = g_pos & 0xFFFF;
        if (off + n > 65536) n = (int)(65536 - off);
        if (g_pos + n > num) n = (int)(num - g_pos);
        uintptr_t cp = Ptr(objs + (uintptr_t)chunk * 8);
        if (!cp || !Rd(cp + (uintptr_t)off * 0x18, items, (size_t)n * 0x18)) { g_pos += n; return; }
        for (int i = 0; i < n; i++) {
            uintptr_t ob = *(uintptr_t*)(items + (size_t)i * 0x18);
            int32_t iflags = *(int32_t*)(items + (size_t)i * 0x18 + 8);                 // FUObjectItem::Flags
            if (!ob || (iflags & 0x30000000)) continue;                                  // Unreachable (1<<28) | PendingKill (1<<29): destroyed player waiting for GC
            if (Ptr(ob + 0x10) != cls) continue;
            if (Get<uint32_t>(ob + 0x8, 0) & 0x30) continue;                             // RF_ClassDefaultObject | RF_ArchetypeObject (Default__BP_PlayerCharacter_C)
            g_cur.push_back(ob);
        }
        g_pos += n;
    }
}
inline int EspSlotIdx(uintptr_t cls) { return (int)(((uint64_t)cls * 0x9E3779B97F4A7C15ULL) >> 53) & 2047; }   // UClass pointers are page aligned: (cls >> 4) put them all in one bucket

inline void EspScanActors(EspPlayerCache& c, uintptr_t me, uintptr_t level, uintptr_t world = 0) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    EspDbg& d = D();
    double t0 = EspNowMs(), now = ImGui::GetTime();
    c.n = 0; d.scanned = 0; d.sSkipClass = d.sSkipHash = d.sSkipNull = 0;
    d.actors = 0; d.actorCount = -1;

    EspCrumb::Set("scan: read ULevel::Actors");
    static std::vector<uintptr_t> buf;
    static EspClsSlot slots[2048];
    for (int i = 0; i < 2048; i++) { slots[i].cnt = 0; }
    auto handle = [&](uintptr_t a, int i, bool force) {
        if (c.n >= EspPlayerCache::MAX) return;
        if (!a) { d.sSkipNull++; return; }
        if (a == me) return;
        uintptr_t cls = Ptr(a + o.U_Class);
        if (!cls) { d.sSkipNull++; return; }
        EspClsSlot* sl = &slots[EspSlotIdx(cls)];
        for (int k = 0; k < 8 && sl->cls && sl->cls != cls; k++) sl = &slots[(EspSlotIdx(cls) + 1 + k) & 2047];
        if (sl->cls != cls) {
            if (sl->cls) { sl = &slots[EspSlotIdx(cls)]; *sl = EspClsSlot(); }      // เต็ม: เขียนทับช่องแรก
            sl->cls = cls; sl->recheck = 0;
        }
        sl->cnt++; sl->rep = a;
        if (!sl->isChar) {
            if (now >= sl->recheck) { sl->recheck = now + 3.0; sl->tests = 0; }      // every 3 s test up to 4 different instances of the class
            if (sl->tests < 4) {
                sl->tests++;
                EspCrumb::Set("scan: check class", i, a);
                if (EspLooksLikeCharacter(a)) sl->isChar = true;
                else if (!sl->logged) {                           // log once why a pawn/character-looking class is refused
                    char cn[64];
                    if (EspNames::Init() && EspNames::Resolve(Get<int32_t>(cls + o.U_Name, -1), cn, sizeof(cn)) &&
                        (strstr(cn, "Char") || strstr(cn, "Pawn") || strstr(cn, "Player") || strstr(cn, "Bot"))) {
                        sl->logged = true;
                        EspLog("CLASS: %s rejected - %s", cn, EspWhyNot(a));
                    }
                }
            }
        }
        if (!sl->isChar && !force) { d.sSkipClass++; return; }
        if (Get<uint8_t>(a + o.SG_CampRelation, 0) == o.Rel_Self) return;
        int k = c.n++;
        c.obj[k] = a; c.cls[k] = cls;
        c.name[k][0] = 0;
        uintptr_t ps = Ptr(a + o.Pawn_PlayerState);
        if (ps) {
            FStr(ps + o.CVPS_DisplayName, c.name[k], sizeof(c.name[k]));
            if (!c.name[k][0]) FStr(ps + o.PS_NamePrivate, c.name[k], sizeof(c.name[k]));
        }
        if (!c.name[k][0]) strlcpy(c.name[k], ps ? "Player" : "Bot", sizeof(c.name[k]));
        c.weapon[k][0] = 0; c.mesh[k] = 0; c.bm[k] = nullptr; c.nArr[k] = 0;
        if (E().weapon)   EspWeaponName(a, c.weapon[k], sizeof(c.weapon[k]));
        if (E().skeleton || E().aim.on) EspDiscoverBones(c, k, a, now);

    };
    uintptr_t lv[64]; int nLv = 0;
    lv[nLv++] = level;
    {   // other loaded levels (the match map is often a streaming level, PersistentLevel stays empty)
        uintptr_t all[64]; int na = EspFindLevels(world, level, all, 64);
        for (int i = 0; i < na && nLv < 64; i++) if (all[i] && all[i] != level) lv[nLv++] = all[i];
    }
    if (me) {   // the pawn's own level / world (UObject::OuterPrivate = +0x20): the match may live in another world than the viewport's
        uintptr_t lcls = Ptr(level + o.U_Class), wcls = world ? Ptr(world + o.U_Class) : 0;
        uintptr_t meLv = Ptr(me + 0x20);
        if (meLv && lcls && Ptr(meLv + o.U_Class) == lcls) {
            uintptr_t meW = Ptr(meLv + 0x20);
            if (meW && wcls && Ptr(meW + o.U_Class) == wcls && meW != world) {
                static double wlog = 0;
                if (now >= wlog) { wlog = now + 15.0; EspLog("SCAN: pawn lives in world 0x%lx, viewport world is 0x%lx -> scanning the pawn's world", (unsigned long)meW, (unsigned long)world); }
                uintptr_t pl = Ptr(meW + o.World_Level);
                if (pl && Ptr(pl + o.U_Class) == lcls) {
                    uintptr_t all2[64]; int n2 = EspFindLevels(meW, pl, all2, 64);
                    bool hasPl = false;
                    for (int i = 0; i < n2 && nLv < 64; i++) { bool dup = false; for (int k = 0; k < nLv; k++) if (lv[k] == all2[i]) dup = true; if (!dup) lv[nLv++] = all2[i]; if (all2[i] == pl) hasPl = true; }
                    if (!hasPl && nLv < 64) lv[nLv++] = pl;
                }
            }
            bool dup = false; for (int k = 0; k < nLv; k++) if (lv[k] == meLv) dup = true;
            if (!dup && nLv < 64) lv[nLv++] = meLv;
        }
    }
    bool findTried = false;
    for (int li = 0; li < nLv; li++) {
    uintptr_t L = lv[li];
    uintptr_t aoff = g_actOff ? g_actOff : o.Level_Actors;
    uintptr_t data = Ptr(L + aoff);
    int count = Get<int>(L + aoff + 8, -1);
    if ((!data || count <= 0) && now >= g_actFindAt) {          // empty array: look for the real offset (the one holding my pawn / controller)
        findTried = true;
        uintptr_t off = 0;
        if (EspFindActorsOff(L, me, d.pc, off) && off != aoff) {
            EspLog("SCAN: ULevel::Actors found at +0x%lx (was +0x%lx) in level 0x%lx", (unsigned long)off, (unsigned long)aoff, (unsigned long)L);
            g_actOff = off; o.Level_Actors = off; aoff = off;
            data = Ptr(L + aoff); count = Get<int>(L + aoff + 8, -1);
        }
    }
    if (li == 0 || count > d.actorCount) { d.actors = data; d.actorCount = count; }
    if (data && count > 0) {
        if (count > kEspMaxActors) count = kEspMaxActors;
        if ((int)buf.size() < count) buf.resize(count);
        if (Rd(data, buf.data(), (size_t)count * sizeof(uintptr_t))) {
            d.scanned += count;
            EspCrumb::Set("scan: filter actors by class");
            for (int i = 0; i < count && c.n < EspPlayerCache::MAX; i++) handle(buf[i], i, false);
        } else EspLog("WARN cannot read ULevel::Actors data at 0x%lx (count=%d)", (unsigned long)data, count);
    }
    }   // for each level

    {   // route 2: UWorld::GameState (+0x1C0) -> PlayerArray (+0x2E0) -> PlayerState::PawnPrivate (+0x328): players that the level's actor list does not show
        uintptr_t ws[2] = { world, 0 };
        if (me) { uintptr_t ml = Ptr(me + 0x20); uintptr_t mw = ml ? Ptr(ml + 0xB8) : 0; if (mw && mw != world) ws[1] = mw; }
        int nPS = 0, nPawn = 0, nAdd = 0, nArr = 0;
        for (int wi = 0; wi < 2; wi++) {
            if (!ws[wi]) continue;
            uintptr_t gs = Ptr(ws[wi] + 0x1C0);
            if (!gs) continue;
            uintptr_t pa = Ptr(gs + 0x2E0); int pn = Get<int>(gs + 0x2E8, -1);
            if (pa < 0x100000000ULL || pn <= 0 || pn > 256) continue;
            uintptr_t pss[256];
            if (!Rd(pa, pss, (size_t)pn * sizeof(uintptr_t))) continue;
            nArr += pn;
            for (int i = 0; i < pn; i++) {
                uintptr_t ps = pss[i];
                if (!ps) continue;
                nPS++;
                uintptr_t pw = Ptr(ps + 0x328);
                if (!pw) continue;
                nPawn++;
                if (pw == me) continue;
                bool dup = false;
                for (int k = 0; k < c.n; k++) if (c.obj[k] == pw) { dup = true; break; }
                if (dup) continue;
                uintptr_t cap = Ptr(pw + o.Char_Capsule);
                float hh = cap ? Get<float>(cap + o.Cap_HalfHeight, 0.f) : 0.f;
                if (!(hh > 10.f && hh < 400.f) || !Ptr(pw + o.A_RootComp)) continue;
                if (!Ptr(pw + o.SG_ASC) || !EspIsSGCharClass(Ptr(pw + o.U_Class))) continue;   // only the game's own character class
                int before = c.n; handle(pw, -1, true); if (c.n > before) nAdd++;
            }
        }
        static double psLog = 0;
        if (now >= psLog) { psLog = now + 20.0; EspLog("PLAYERS: PlayerArray %d (states %d), with pawn %d, added from it %d, cache %d", nArr, nPS, nPawn, nAdd, c.n); }
    }
    if (findTried) g_actFindAt = now + 3.0;
    if (me) {   // instances of my pawn's class found through GUObjectArray (other players, whatever world / level they sit in)
        uintptr_t meCls = Ptr(me + o.U_Class);
        for (size_t j = 0; j < EspObj::g_list.size() && c.n < EspPlayerCache::MAX; j++) {
            uintptr_t a = EspObj::g_list[j];
            if (!a || a == me || Ptr(a + o.U_Class) != meCls) continue;
            bool dup = false;
            for (int k = 0; k < c.n; k++) if (c.obj[k] == a) { dup = true; break; }
            if (dup || !EspLooksLikeCharacter(a)) continue;
            handle(a, -1, true);
        }
    }
    {   // nothing found: every 30 s list the pawn-like classes that exist (name x count - why refused)
        static double dumpAt = 0;
        if (c.n == 0 && now >= dumpAt && EspNames::Init()) {
            dumpAt = now + 30.0;
            EspLog("SCAN: %d levels, %d actors read, 0 characters - pawn-like classes:", nLv, d.scanned);
            if (me) {                                                   // does my own pawn pass the character check? (if not, the check is wrong for this game)
                char mn[64] = "?"; uintptr_t mc = Ptr(me + o.U_Class);
                if (mc) EspNames::Resolve(Get<int32_t>(mc + o.U_Name, -1), mn, sizeof(mn));
                EspLog("  ME: %s - %s", mn, EspWhyNot(me));
            }
            for (int pass = 0; pass < 2; pass++) {                      // pass 0 = top classes by count, pass 1 = pawn-like names / capsule classes
                if (pass == 0) {
                    static bool used[2048];
                    memset(used, 0, sizeof(used));
                    for (int k = 0; k < 8; k++) {
                        int best = -1;
                        for (int i = 0; i < 2048; i++) if (!used[i] && slots[i].cls && slots[i].cnt > 0 && (best < 0 || slots[i].cnt > slots[best].cnt)) best = i;
                        if (best < 0) break;
                        used[best] = true;
                        char cn[64];
                        if (EspNames::Resolve(Get<int32_t>(slots[best].cls + o.U_Name, -1), cn, sizeof(cn))) EspLog("  top: %s x%d", cn, slots[best].cnt);
                    }
                    continue;
                }
            int shown = 0;
            for (int i = 0; i < 2048 && shown < 14; i++) {
                EspClsSlot& sl = slots[i];
                if (!sl.cls || sl.cnt <= 0 || !sl.rep) continue;
                char cn[64];
                bool named = EspNames::Resolve(Get<int32_t>(sl.cls + o.U_Name, -1), cn, sizeof(cn));
                if (!named) snprintf(cn, sizeof(cn), "?name#%d", (int)Get<int32_t>(sl.cls + o.U_Name, -1));
                uintptr_t capp = Ptr(sl.rep + o.Char_Capsule);
                float caph = capp ? Get<float>(capp + o.Cap_HalfHeight, 0.f) : 0.f;
                bool capsuleCls = capp && caph > 10.f && caph < 400.f && Ptr(sl.rep + o.A_RootComp);
                if (!capsuleCls && !(named && (strstr(cn, "Char") || strstr(cn, "Pawn") || strstr(cn, "Bot") || strstr(cn, "Monster") || strstr(cn, "Role") || strstr(cn, "Hero") || strstr(cn, "Mob") || strstr(cn, "Enemy")))) continue;
                EspLog("  %s x%d - %s", cn, sl.cnt, EspWhyNot(sl.rep));
                shown++;
            }
            }
        }
    }
    d.cached = c.n;
    d.namesOk = EspNames::g_ok;
    { int ready = 0; for (int i = 0; i < c.n; i++) if (c.bm[i] && c.nArr[i] > 0) ready++; d.bmReady = ready; }
    d.scanMs = EspNowMs() - t0;
    d.lastScanAt = ImGui::GetTime();
    if (d.cached != d.lastLoggedCached) {
        d.lastLoggedCached = d.cached;
        EspLog("scan: actors=%d  characters=%d  (not character=%d, null=%d)  %.2fms", d.scanned, d.cached, d.sSkipClass, d.sSkipNull, d.scanMs);
    }
}

// เช็ค Mach-O header ของโมดูล (ข้อมูลไว้ดูใน DEBUG)
inline void EspSelfTestRva() {
    EspDbg& d = D();
    uintptr_t b = GameData::Base();
    d.machOk = b && *(volatile const uint32_t*)b == 0xFEEDFACFu;
    d.textSize = 0;
    if (d.machOk) { unsigned long sz = 0; if (getsegmentdata((const struct mach_header_64*)b, "__TEXT", &sz)) d.textSize = sz; }
}

// ------------------------------------------------------------
//  CHAMS  -  ใช้ระบบ outline ของเกมเอง (CVCharacterAvatarComponent::SetCampOutlineConfig)
//   - เกมมี outline ศัตรู/เพื่อนอยู่แล้ว (bHasCampOutline + OutlineConfig = ESGCampSettingOptions)
//   - ตั้ง OutlineConfig ของ avatar ศัตรู = EEnemyOnly(2) (หรือ ETeammateAndEnemy(3)) แล้วเรียก SetCampOutlineConfig เพื่อให้เกม refresh
//   - ProcessEvent ต้องเรียกจากเธรดเกม (ไม่ใช่เธรดวาดเมนู)  ->  patch vtable slot 68 (UObject::ProcessEvent) ของคลาสตัวละคร
//     แล้วทำงานที่รอคิวไว้ในเธรดเกม (arm64e: ปิดไว้เพราะ vtable ถูก sign - ใช้ได้กับ slice arm64)
//   - ปิด chams = คืนค่า OutlineConfig / bHasCampOutline เดิมของแต่ละตัว
//   offset ทั้งหมดมาจาก dump 1.26.0:  ASGBaseCharacter::AvatarComp 0xE20 | bHasCampOutline 0xC08 | OutlineConfig 0xC09
// ------------------------------------------------------------
#ifndef __has_feature
#define __has_feature(x) 0
#endif
namespace EspChams {
    using namespace EspMem;
    enum : uint8_t { C_NONE = 0, C_ENEMY = 2, C_TEAM_ENEMY = 3 };                 // ESGCampSettingOptions
    constexpr uintptr_t AVATAR_COMP = 0xE20, HAS_OUTLINE = 0xC08, OUTLINE_CFG = 0xC09;
    constexpr uintptr_t UField_Next = 0x28, UStruct_Super = 0x40, UStruct_Children = 0x48, UFunc_Flags = 0xB0;
    constexpr int PE_SLOT = 68;                                                    // ProcessEventIdx = 0x44
    typedef void (*PEFn)(void*, void*, void*);

    struct Job { uintptr_t actor, cls, avatar; uint8_t cfg, has; };
    inline Job g_q[32];
    inline volatile int g_qn = 0, g_lock = 0;
    inline uintptr_t g_fn = 0;                       // UFunction* SetCampOutlineConfig
    inline double g_fnRetry = 0;
    inline long long g_done = 0, g_skipped = 0;      // ตัวนับไว้ดูใน DEBUG
    // งานเรียกฟังก์ชันทั่วไป (SwitchCameraViewMode / K2_SetRelativeRotation) - ส่ง params เป็นไบต์ดิบ
    struct GJob { uintptr_t actor, cls, obj, fn; uint32_t size; uint8_t buf[0xA0];
                  uintptr_t chkAddr, chkVal; uintptr_t wAddr; int32_t wVal; uintptr_t dAddr; uint8_t dVal; };   // chk = ตรวจก่อนทำ / w,d = เขียนค่าก่อนเรียกฟังก์ชัน (ในเธรดเกม)
    inline GJob g_gq[8], g_spin;
    inline volatile int g_gn = 0;
    inline volatile bool g_spinSet = false;          // ช่องเดียวสำหรับตัวหมุน (เก็บค่าล่าสุดเท่านั้น ไม่ต่อคิว)

    struct HookEnt { uintptr_t vt; PEFn orig; };
    inline HookEnt g_hooks[8];
    inline volatile int g_nHooks = 0;
    inline bool g_hookWarned = false;
    inline PEFn g_peOrig = nullptr;                  // trampoline to the real ProcessEvent while the Dobby inline hook is active
    inline int  g_inline = 0;                        // 0 = not tried yet, 1 = inline hook active, -1 = unavailable (vtable hook is used)
    inline PEFn RawPE() { return g_peOrig ? g_peOrig : (PEFn)GameData::A(GameData::O().ProcessEvent); }   // never goes through our own hook

    inline void RunG(const GJob& j) {
        GameData::Off& o = GameData::O();
        if (!j.fn || !j.obj || Ptr(j.actor + o.U_Class) != j.cls) { g_skipped++; return; }
        if (j.chkAddr && Ptr(j.chkAddr) != j.chkVal) { g_skipped++; return; }
        if (j.wAddr) *(int32_t*)j.wAddr = j.wVal;
        if (j.dAddr) *(uint8_t*)j.dAddr = j.dVal;
        PEFn raw = RawPE();
        uint8_t buf[0xA0]; memset(buf, 0, sizeof(buf));
        memcpy(buf, j.buf, j.size <= sizeof(buf) ? j.size : sizeof(buf));
        raw((void*)j.obj, (void*)j.fn, buf);
        g_done++;
    }
    inline void Drain() {                            // เรียกในเธรดเกม (ผ่าน PEHook)
        static volatile bool busy = false;
        if (busy || (g_qn <= 0 && g_gn <= 0 && !g_spinSet)) return;
        if (__sync_lock_test_and_set(&g_lock, 1)) return;           // ไม่รอ lock - ไม่ให้เธรดเกมสะดุด
        Job jobs[8]; int n = g_qn < 8 ? g_qn : 8;
        for (int i = 0; i < n; i++) jobs[i] = g_q[i];
        for (int i = n; i < g_qn; i++) g_q[i - n] = g_q[i];
        g_qn -= n;
        GJob gj[4]; int gn = g_gn < 4 ? g_gn : 4;
        for (int i = 0; i < gn; i++) gj[i] = g_gq[i];
        for (int i = gn; i < g_gn; i++) g_gq[i - gn] = g_gq[i];
        g_gn -= gn;
        GJob sp; bool hasSp = g_spinSet;
        if (hasSp) { sp = g_spin; g_spinSet = false; }
        __sync_lock_release(&g_lock);
        busy = true;
        GameData::Off& o = GameData::O();
        PEFn raw = RawPE();
        for (int i = 0; i < n; i++) {
            const Job& j = jobs[i];
            if (!g_fn || Ptr(j.actor + o.U_Class) != j.cls || Ptr(j.actor + AVATAR_COMP) != j.avatar) { g_skipped++; continue; }   // actor ถูกทำลายแล้ว
            *(uint8_t*)(j.avatar + HAS_OUTLINE) = j.has;
            uint8_t parm = j.cfg;
            raw((void*)j.avatar, (void*)g_fn, &parm);
            g_done++;
        }
        for (int i = 0; i < gn; i++) RunG(gj[i]);
        if (hasSp) RunG(sp);
        busy = false;
    }
    inline void PEHook(void* self, void* fn, void* parms) {
        PEFn orig = nullptr;
        uintptr_t vt = self ? *(uintptr_t*)self : 0;
        for (int i = 0; i < g_nHooks; i++) if (g_hooks[i].vt == vt) { orig = g_hooks[i].orig; break; }
        if (g_qn > 0 || g_gn > 0 || g_spinSet) Drain();
        if (orig) orig(self, fn, parms);
    }
    // Replacement for the base UObject::ProcessEvent (inline hook). Same rule as PEHook: only run queued jobs when the
    // call comes from an object whose class vtable was registered by InstallHook (= a character class on the game thread).
    inline void PEInline(void* self, void* fn, void* parms) {
        PEFn orig = g_peOrig;
        if (!orig) return;
        if ((g_qn > 0 || g_gn > 0 || g_spinSet) && self) {
            const uintptr_t vt = *(uintptr_t*)self;
            for (int i = 0; i < g_nHooks; i++) if (g_hooks[i].vt == vt) { Drain(); break; }
        }
        orig(self, fn, parms);
    }
    // Installs the Dobby hook once. The caller has already checked that this build's vtable slot 68 really holds the
    // function at GameData::Off::ProcessEvent, so a wrong RVA never gets patched.
    inline bool EnsureInline(uintptr_t pe) {
        if (g_inline) return g_inline > 0;
        g_inline = -1;
        if (kPEMode == 0) return false;
        if (!DobbyShim::kCompiledIn) { EspLog("CHAMS: Dobby not linked (no dobby/libdobby.a at build time) - vtable hook"); return false; }
        if (kPEMode == 1 && !DobbyShim::CodePatchingAllowed()) {
            EspLog("CHAMS: process is not CS_DEBUGGED (no JIT) - inline hook skipped, vtable hook"); return false;
        }
        g_peOrig = nullptr;
        const int rc = DobbyShim::Hook((void*)pe, (void*)&PEInline, (void**)&g_peOrig);
        if (rc != 0 || !g_peOrig) {
            EspLog("CHAMS: DobbyHook failed (rc=%d) at 0x%lx - vtable hook", rc, (unsigned long)pe);
            if (rc == 0) DobbyShim::Unhook((void*)pe);
            g_peOrig = nullptr; return false;
        }
        g_inline = 1;
        EspLog("CHAMS: Dobby inline hook on ProcessEvent 0x%lx (trampoline 0x%lx)", (unsigned long)pe, (unsigned long)g_peOrig);
        return true;
    }
    inline bool InstallHook(uintptr_t actor) {
#if __has_feature(ptrauth_calls)
        if (!g_hookWarned) { g_hookWarned = true; EspLog("CHAMS: arm64e slice - vtable hook disabled (use the arm64 build)"); }
        return false;
#else
        uintptr_t vt = Ptr(actor);
        if (!vt) return false;
        for (int i = 0; i < g_nHooks; i++) if (g_hooks[i].vt == vt) return true;
        if (g_nHooks >= 8) return false;
        uintptr_t slot = vt + (uintptr_t)PE_SLOT * 8, cur = Ptr(slot);
        if (!cur) return false;
        {   // preferred path: one inline hook on the base ProcessEvent; this vtable is only registered so PEInline knows it
            const uintptr_t pe = GameData::A(GameData::O().ProcessEvent);
            if (cur == pe && pe && EnsureInline(pe)) {
                g_hooks[g_nHooks].vt = vt; g_hooks[g_nHooks].orig = g_peOrig;
                __sync_synchronize();
                g_nHooks = g_nHooks + 1;
                EspLog("CHAMS: vtable 0x%lx registered for the inline ProcessEvent hook", (unsigned long)vt);
                return true;
            }
        }
        vm_address_t pg = (vm_address_t)(slot & ~((uintptr_t)vm_page_size - 1));
        vm_prot_t origProt = VM_PROT_READ;
        {   // remember the real protection of the page so it can be restored exactly
            vm_address_t ra = pg; vm_size_t rs = 0; vm_region_basic_info_data_64_t ri; mach_msg_type_number_t rc = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t on = MACH_PORT_NULL;
            if (vm_region_64(mach_task_self(), &ra, &rs, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&ri, &rc, &on) == KERN_SUCCESS && ra <= pg) origProt = ri.protection;
        }
        if (vm_protect(mach_task_self(), pg, vm_page_size, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) {
            EspLog("CHAMS: vm_protect failed on vtable 0x%lx", (unsigned long)vt); return false;
        }
        g_hooks[g_nHooks].vt = vt; g_hooks[g_nHooks].orig = (PEFn)cur;
        __sync_synchronize();
        g_nHooks = g_nHooks + 1;
        *(uintptr_t*)slot = (uintptr_t)&PEHook;
        vm_protect(mach_task_self(), pg, vm_page_size, FALSE, origProt);
        EspLog("CHAMS: ProcessEvent hook on vtable 0x%lx (orig 0x%lx%s)", (unsigned long)vt, (unsigned long)cur,
               cur == GameData::A(GameData::O().ProcessEvent) ? "" : " - differs from the base PE");
        return true;
#endif
    }

    // หา UFunction* "SetCampOutlineConfig" จาก class ของ avatar (เดินรายการ UStruct::Children ขึ้นไปตาม SuperStruct)
    inline uintptr_t FindFn(uintptr_t avatar) {
        if (g_fn) return g_fn;
        double now = ImGui::GetTime();
        if (now < g_fnRetry) return 0;
        g_fnRetry = now + 3.0;
        if (!EspNames::Init()) return 0;
        GameData::Off& o = GameData::O();
        uintptr_t cls = Ptr(avatar + o.U_Class);
        for (int depth = 0; cls && depth < 10; depth++) {
            uintptr_t f = Ptr(cls + UStruct_Children);
            for (int k = 0; f && k < 4096; k++) {
                char nm[64];
                if (EspNames::Resolve(Get<int32_t>(f + o.U_Name, -1), nm, sizeof(nm)) && strcmp(nm, "SetCampOutlineConfig") == 0) {
                    uint32_t fl = Get<uint32_t>(f + UFunc_Flags, 0);
                    if (!(fl & 0x400)) { EspLog("CHAMS: SetCampOutlineConfig found but not native (flags 0x%x)", fl); return 0; }
                    g_fn = f; EspLog("CHAMS: UFunction SetCampOutlineConfig = 0x%lx", (unsigned long)f); return f;
                }
                f = Ptr(f + UField_Next);
            }
            cls = Ptr(cls + UStruct_Super);
        }
        EspLog("CHAMS: SetCampOutlineConfig not found in the avatar class chain");
        return 0;
    }

    struct Tr { uintptr_t actor, cls, avatar; uint8_t origHas, origCfg; double seen, lastPush; };
    inline Tr g_tr[64];
    inline int g_nTr = 0;

    inline void Push(uintptr_t actor, uintptr_t cls, uintptr_t avatar, uint8_t cfg, uint8_t has) {
        while (__sync_lock_test_and_set(&g_lock, 1)) {}
        if (g_qn < 32) g_q[g_qn++] = Job{ actor, cls, avatar, cfg, has };
        __sync_lock_release(&g_lock);
    }

    // เรียกต่อตัวละครที่ไม่ใช่เรา ทุกเฟรมที่อ่านเกม (จาก EspFetch)
    inline void Touch(uintptr_t p, uintptr_t cls, uint8_t rel, double now) {
        EspCfg& e = E(); GameData::Off& o = GameData::O();
        if (!(rel == o.Rel_Enemy || (e.chamsMode >= 1 && rel == o.Rel_Team))) return;
        uintptr_t av = Ptr(p + AVATAR_COMP);
        if (!av) return;
        Tr* t = nullptr;
        for (int i = 0; i < g_nTr; i++) if (g_tr[i].actor == p) { t = &g_tr[i]; break; }
        if (t && (t->cls != cls || t->avatar != av)) { *t = g_tr[--g_nTr]; t = nullptr; }      // ที่อยู่ถูกใช้ซ้ำ
        if (!t) {
            if (g_nTr >= 64) return;
            t = &g_tr[g_nTr++];
            *t = Tr{ p, cls, av, Get<uint8_t>(av + HAS_OUTLINE, 0), Get<uint8_t>(av + OUTLINE_CFG, 0), now, 0 };
        }
        t->seen = now;
        const uint8_t want = e.chamsMode == 0 ? C_ENEMY : C_TEAM_ENEMY;
        if (Get<uint8_t>(av + OUTLINE_CFG, 0) == want && Get<uint8_t>(av + HAS_OUTLINE, 0) == 1) return;   // เปิดอยู่แล้ว
        if (now - t->lastPush < 1.0) return;                                                               // เกมตั้งค่ากลับ? ลองใหม่ได้วินาทีละครั้ง
        if (!FindFn(av) || !InstallHook(p)) return;
        t->lastPush = now;
        Push(p, cls, av, want, 1);
    }
    // ลบตัวที่หายไปแล้ว (เรียกท้าย EspFetch)
    inline void Sweep(double now) {
        for (int i = 0; i < g_nTr; ) { if (now - g_tr[i].seen > 5.0) g_tr[i] = g_tr[--g_nTr]; else i++; }
    }
    // ---- TPP + ตัวหมุน (ตัวละครของเราเอง) ----------------------------------------------------
    inline uintptr_t g_fnCam = 0, g_fnRot = 0;
    inline double g_fnCamRetry = 0, g_fnRotRetry = 0, g_camPush = 0;
    inline uintptr_t g_me = 0, g_meCls = 0, g_spinMesh = 0;
    inline bool g_camOn = false, g_spinOn = false;
    inline float g_baseRot[3] = { 0, 0, 0 };
    inline int     g_modeOff = -1;                      // offset of the camera view-mode byte on the pawn (found at run time)
    inline uint8_t g_origMode = 0;                      // value of that byte before TPP was switched on (= first-person)
    inline bool    g_calib = false;
    inline double  g_calibAt = 0, g_restoreUntil = 0, g_restoreNext = 0;
    enum { MODE_FROM = 0x300, MODE_SIZE = 0xF00 };
    inline uint8_t g_modeSnap[MODE_SIZE];

    // หา UFunction จากชื่อ (เดิน Children ตาม SuperStruct ของ class ของ obj)
    inline uintptr_t FindFnIn(uintptr_t obj, const char* name, uintptr_t& cache, double& retry) {
        if (cache) return cache;
        double now = ImGui::GetTime();
        if (now < retry) return 0;
        retry = now + 3.0;
        if (!obj || !EspNames::Init()) return 0;
        GameData::Off& o = GameData::O();
        uintptr_t cls = Ptr(obj + o.U_Class);
        for (int depth = 0; cls && depth < 12; depth++) {
            uintptr_t f = Ptr(cls + UStruct_Children);
            for (int k = 0; f && k < 4096; k++) {
                char nm[64];
                if (EspNames::Resolve(Get<int32_t>(f + o.U_Name, -1), nm, sizeof(nm)) && strcmp(nm, name) == 0) {
                    if (!(Get<uint32_t>(f + UFunc_Flags, 0) & 0x400)) { EspLog("LOCAL: %s found but not native", name); return 0; }
                    cache = f; EspLog("LOCAL: UFunction %s = 0x%lx", name, (unsigned long)f); return f;
                }
                f = Ptr(f + UField_Next);
            }
            cls = Ptr(cls + UStruct_Super);
        }
        EspLog("LOCAL: %s not found", name);
        return 0;
    }
    inline void PushG(uintptr_t actor, uintptr_t cls, uintptr_t obj, uintptr_t fn, const void* parm, uint32_t size) {
        GJob j; memset(&j, 0, sizeof(j));
        j.actor = actor; j.cls = cls; j.obj = obj; j.fn = fn; j.size = size > sizeof(j.buf) ? (uint32_t)sizeof(j.buf) : size;
        memcpy(j.buf, parm, j.size);
        while (__sync_lock_test_and_set(&g_lock, 1)) {}
        if (g_gn < 8) g_gq[g_gn++] = j;
        __sync_lock_release(&g_lock);
    }
    inline void SetRot(uintptr_t me, uintptr_t cls, uintptr_t mesh, uintptr_t fn, float p, float y, float r, bool latest) {
        uint8_t b[0xA0]; memset(b, 0, sizeof(b));
        memcpy(b, &p, 4); memcpy(b + 4, &y, 4); memcpy(b + 8, &r, 4);          // FRotator (Pitch, Yaw, Roll) ; bSweep = 0, bTeleport = 0
        if (!latest) { PushG(me, cls, mesh, fn, b, sizeof(b)); return; }
        GJob j; memset(&j, 0, sizeof(j));
        j.actor = me; j.cls = cls; j.obj = mesh; j.fn = fn; j.size = sizeof(b); memcpy(j.buf, b, sizeof(b));
        while (__sync_lock_test_and_set(&g_lock, 1)) {}
        g_spin = j; g_spinSet = true;
        __sync_lock_release(&g_lock);
    }
    // ---- สกินอาวุธ (อาวุธที่ถืออยู่ของเรา) ---------------------------------------------------------
    //   ASGBaseWeapon::WeaponAvatarID (0x428) = ID สกิน  ->  เขียนค่าใหม่ แล้วสั่งให้ USGWeaponAvatarComponent โหลดโมเดล/วัสดุใหม่
    //   ทำงานทั้งหมดในเธรดเกม (ผ่าน PEHook/Drain)   |  ค่า ID ของแต่ละสกินไม่อยู่ใน dump (อยู่ใน data table ของเกม) -> ใช้ค่าที่อ่านจากอาวุธในเกมได้ที่แถว INFO
    struct SkinTr { uintptr_t weapon, cls, comp; int32_t origId; int32_t wid; double last; };
    inline SkinTr g_sk[8];
    inline int g_skN = 0;
    inline uintptr_t g_fnMark = 0, g_fnPut = 0;
    inline double g_fnMarkRetry = 0, g_fnPutRetry = 0;
    inline long long g_skPush = 0;

    inline void PushSkin(const SkinTr& t, int32_t newId, int mode, uintptr_t fnMark, uintptr_t fnPut) {
        GameData::Off& o = GameData::O();
        GJob j; memset(&j, 0, sizeof(j));
        j.actor = t.weapon; j.cls = t.cls; j.obj = t.comp;
        j.chkAddr = t.weapon + o.BW_AvatarComp; j.chkVal = t.comp;          // AvatarComp ต้องยังเป็นตัวเดิม
        j.wAddr = t.weapon + o.BW_WeaponAvatarID; j.wVal = newId;
        if (mode == 1 && fnPut) {                                           // PutOnEquipment(FSGAvatarItemDefineID{ItemId, ItemType})
            j.fn = fnPut; int32_t id = newId; memcpy(j.buf, &id, 4); j.buf[4] = 0; j.size = 8;
        } else {                                                            // bAvatarDataDirty = 1  แล้ว MarkNeedRefreshMesh()
            j.fn = fnMark; j.dAddr = t.comp + o.AC_AvatarDirty; j.dVal = 1; j.size = 0;
        }
        while (__sync_lock_test_and_set(&g_lock, 1)) {}
        if (g_gn < 8) g_gq[g_gn++] = j;
        __sync_lock_release(&g_lock);
        g_skPush++;
    }
    // เรียกทุกเฟรมที่อ่านเกม (me = AcknowledgedPawn)
    inline void WeaponSkin(uintptr_t me, double now) {
        EspCfg& e = E(); GameData::Off& o = GameData::O();
        uintptr_t w = Ptr(me + o.SG_CurWeapon);
        if (!w) return;
        uintptr_t wcls = Ptr(w + o.U_Class), comp = Ptr(w + o.BW_AvatarComp);
        if (!wcls || !comp) return;
        int32_t wid = Get<int32_t>(w + o.BW_WeaponID, 0), cur = Get<int32_t>(w + o.BW_WeaponAvatarID, 0);
        g_skInfoWid = wid; g_skInfoAid = cur;
        if (e.wskinId <= 0) return;                                          // 0 = แค่แสดงข้อมูล
        if (e.wskinTarget > 0 && wid != e.wskinTarget) return;
        SkinTr* t = nullptr;
        for (int i = 0; i < g_skN; i++) if (g_sk[i].weapon == w) { t = &g_sk[i]; break; }
        if (t && (t->cls != wcls || t->comp != comp)) { *t = g_sk[--g_skN]; t = nullptr; }   // ที่อยู่ถูกใช้ซ้ำ
        if (!t) {
            if (g_skN >= 8) g_skN = 0;                                       // เต็ม: เริ่มใหม่ (ค่าเดิมของตัวเก่าจะไม่ถูกคืน แต่เกมสร้างอาวุธใหม่ทุกรอบอยู่แล้ว)
            t = &g_sk[g_skN++];
            *t = SkinTr{ w, wcls, comp, cur, wid, 0 };
        }
        if (cur == e.wskinId) return;                                        // ใส่แล้ว
        if (now - t->last < 1.0) return;                                     // เกมตั้งค่ากลับ -> ลองใหม่ได้วินาทีละครั้ง
        uintptr_t fm = FindFnIn(comp, "MarkNeedRefreshMesh", g_fnMark, g_fnMarkRetry);
        uintptr_t fp = e.wskinMode == 1 ? FindFnIn(comp, "PutOnEquipment", g_fnPut, g_fnPutRetry) : 0;
        if (e.wskinMode == 1 ? !fp : !fm) return;
        if (!InstallHook(me)) return;
        t->last = now;
        PushSkin(*t, e.wskinId, e.wskinMode, fm, fp);
        EspLog("SKIN: weapon %d avatar %d -> %d (mode %d)", (int)wid, (int)cur, (int)e.wskinId, e.wskinMode);
    }
    // ปิดสกิน -> คืน WeaponAvatarID เดิมของทุกอาวุธที่แตะไว้
    inline void RestoreSkin() {
        GameData::Off& o = GameData::O(); EspCfg& e = E();
        for (int i = 0; i < g_skN; i++) {
            const SkinTr& t = g_sk[i];
            if (Ptr(t.weapon + o.U_Class) != t.cls || Ptr(t.weapon + o.BW_AvatarComp) != t.comp) continue;
            uintptr_t fm = g_fnMark ? g_fnMark : 0, fp = g_fnPut;
            if (e.wskinMode == 1 ? !fp : !fm) continue;
            PushSkin(t, t.origId, e.wskinMode, fm, fp);
        }
        g_skN = 0;
    }
    // เรียกทุกเฟรมที่อ่านเกม  (me = AcknowledgedPawn)
    inline void Local(uintptr_t me, double now) {
        EspCfg& e = E(); GameData::Off& o = GameData::O();
        uintptr_t cls = Ptr(me + o.U_Class);
        if (me != g_me || cls != g_meCls) { g_me = me; g_meCls = cls; g_camOn = false; g_spinOn = false; g_camPush = 0; g_spinMesh = 0; g_calib = false; g_restoreUntil = 0; }   // ตัวละครใหม่ (เกิดใหม่)
        if (e.wskin) WeaponSkin(me, now);
        if (!e.tpp && !e.spin) return;
        if (!InstallHook(me)) return;
        if (e.tpp) {
            g_restoreUntil = 0;
            if (!g_camOn) {                                         // SDK: ASGBaseCharacter::CurCameraStatus.CameraMode (+0x1248): 0 = FPP, 1 = TPP
                uint8_t cur = Get<uint8_t>(me + 0x1248, 255);
                if (cur <= 1) { g_modeOff = 0x1248; g_origMode = cur; }
            }
            // push SwitchCameraViewMode(1) once; afterwards only when the game switched back (mode byte known) or every 10 s (unknown)
            bool need = !g_camOn;
            if (g_camOn) {
                if (g_modeOff >= 0) need = Get<uint8_t>(me + g_modeOff, 1) != 1 && now - g_camPush > 1.0;
                else need = now - g_camPush > 10.0;
            }
            if (need) {
                uintptr_t fn = FindFnIn(me, "SwitchCameraViewMode", g_fnCam, g_fnCamRetry);
                if (fn) {
                    if (!g_camOn && g_modeOff < 0 && !g_calib && Rd(me + MODE_FROM, g_modeSnap, MODE_SIZE)) { g_calib = true; g_calibAt = now; }
                    uint8_t m = 1; PushG(me, cls, me, fn, &m, 1); g_camPush = now; g_camOn = true;
                }
            }
            if (g_calib && now - g_calibAt > 0.6) {                 // which byte of the pawn changed to 1 ? = the view mode
                g_calib = false;
                static uint8_t nw[MODE_SIZE];
                if (Rd(me + MODE_FROM, nw, MODE_SIZE)) {
                    int cnt = 0, first = -1; uint8_t fo = 0;
                    for (int i = 0; i < MODE_SIZE; i++)
                        if (nw[i] == 1 && g_modeSnap[i] != 1 && g_modeSnap[i] <= 3) { if (cnt == 0) { first = i; fo = g_modeSnap[i]; } if (cnt < 6) EspLog("LOCAL: view-mode candidate +0x%x (was %d)", MODE_FROM + i, (int)g_modeSnap[i]); cnt++; }
                    if (cnt == 1) { g_modeOff = MODE_FROM + first; g_origMode = fo; EspLog("LOCAL: camera view mode byte at pawn+0x%x, first-person value = %d", g_modeOff, (int)g_origMode); }
                    else EspLog("LOCAL: view mode not pinned down (%d candidates) - restore uses 0", cnt);
                }
            }
        }
        if (e.spin) {                                               // หมุน ACharacter::Mesh (RelativeRotation.Yaw) ผ่าน K2_SetRelativeRotation
            uintptr_t mesh = Ptr(me + o.Char_Mesh);
            uintptr_t fn = mesh ? FindFnIn(mesh, "K2_SetRelativeRotation", g_fnRot, g_fnRotRetry) : 0;
            if (mesh && fn) {
                if (!g_spinOn || mesh != g_spinMesh) {
                    float r[3];
                    if (!Rd(mesh + o.SC_RelRotation, r, 12) || !EspFin(r[0]) || !EspFin(r[1]) || !EspFin(r[2])) return;
                    memcpy(g_baseRot, r, 12); g_spinMesh = mesh; g_spinOn = true;
                    EspLog("LOCAL: spin base rotation (%.1f, %.1f, %.1f)", r[0], r[1], r[2]);
                }
                float yaw = fmodf(g_baseRot[1] + (float)(now * e.spinSpeed), 360.f);
                SetRot(me, cls, mesh, fn, g_baseRot[0], yaw, g_baseRot[2], true);
            }
        }
    }

    // ปิดฟีเจอร์ -> คืนมุมกล้อง / ทิศโมเดลเดิม
    inline void RestoreLocal() {
        EspCfg& e = E(); GameData::Off& o = GameData::O();
        bool alive = g_me && Ptr(g_me + o.U_Class) == g_meCls;
        if (!e.tpp && g_camOn) {                                    // switch back to first person - repeated for 3 s so it sticks
            double now = ImGui::GetTime();
            if (g_restoreUntil == 0) { g_restoreUntil = now + 3.0; g_restoreNext = 0; }
            if (alive && g_fnCam && now >= g_restoreNext) {
                uint8_t m = g_modeOff >= 0 ? g_origMode : 0;
                PushG(g_me, g_meCls, g_me, g_fnCam, &m, 1);
                g_restoreNext = now + 0.4;
            }
            if (!alive || now >= g_restoreUntil) { g_camOn = false; g_restoreUntil = 0; }
        }
        if (!e.spin && g_spinOn) {
            if (alive && g_fnRot && g_spinMesh) SetRot(g_me, g_meCls, g_spinMesh, g_fnRot, g_baseRot[0], g_baseRot[1], g_baseRot[2], false);
            g_spinOn = false;
        }
    }
    // ปิด chams: คืนค่าเดิมทุกตัว
    inline void Restore() {
        GameData::Off& o = GameData::O();
        for (int i = 0; i < g_nTr; i++) {
            const Tr& t = g_tr[i];
            if (g_fn && Ptr(t.actor + o.U_Class) == t.cls && Ptr(t.actor + AVATAR_COMP) == t.avatar) Push(t.actor, t.cls, t.avatar, t.origCfg, t.origHas);
        }
        g_nTr = 0;
    }
}



// ------------------------------------------------------------
//  WALL CHECK  -  is this enemy visible, or behind a wall?
//   UE4 writes UPrimitiveComponent::LastRenderTime (= World->TimeSeconds) every frame a mesh is really rendered
//   (after the renderer's occlusion culling). Mesh rendered in the last ~0.15 s  =>  visible.  Older  =>  hidden.
//   The offset is not in the dump (not a UPROPERTY), so it is found at run time:
//     UE4.26 keeps three consecutive floats  LastSubmitTime, LastRenderTime, LastRenderTimeOnScreen  (default -1000).
//     Sample every character's mesh for a few seconds; the middle float of the triple whose values are sometimes "now"
//     and sometimes old (or -1000) is LastRenderTime.   World time = PlayerCameraManager::CameraCachePrivate.TimeStamp.
//   Limits: if the game has occlusion culling OFF, every enemy inside the screen counts as visible (nothing to read).
// ------------------------------------------------------------
namespace EspVis {
    using namespace EspMem;
    enum { VFROM = 0x200, VTO = 0x558, NK = (VTO - VFROM) / 4 };     // floats scanned inside a mesh component
    inline int    g_off = -1;                  // offset of LastRenderTime, -1 = unknown
    inline bool   g_ready = false;
    inline float  g_camTime = 0.f;             // world time of the current frame
    inline double g_next = 0, g_since = 0;
    inline int    g_samples = 0, g_vis = 0, g_hid = 0;
    inline uint32_t g_n[NK], g_recent[NK], g_stale[NK], g_future[NK];

    inline void ResetStats() {
        memset(g_n, 0, sizeof(g_n)); memset(g_recent, 0, sizeof(g_recent)); memset(g_stale, 0, sizeof(g_stale)); memset(g_future, 0, sizeof(g_future));
        g_samples = 0; g_since = 0;
    }
    // mesh components of a character (distinct, non-null)
    inline int Meshes(uintptr_t a, uintptr_t out[3]) {
        GameData::Off& o = GameData::O();
        const uintptr_t raw[3] = { Ptr(a + o.SG_TPPMesh), Ptr(a + o.SG_MasterMesh), Ptr(a + o.Char_Mesh) };
        int n = 0;
        for (int i = 0; i < 3; i++) {
            if (!raw[i]) continue;
            bool dup = false;
            for (int j = 0; j < n; j++) if (out[j] == raw[i]) dup = true;
            if (!dup) out[n++] = raw[i];
        }
        return n;
    }
    // seconds since the character was last rendered (freshest of its meshes). false = cannot tell
    inline bool Age(uintptr_t a, float* age) {
        if (!g_ready || g_off < 0) return false;
        uintptr_t m[3]; const int n = Meshes(a, m);
        bool any = false; float best = -1.0e9f;
        for (int i = 0; i < n; i++) {
            float v;
            if (!Rd(m[i] + (uintptr_t)g_off, &v, 4) || !EspFin(v)) continue;
            if (!any || v > best) { best = v; any = true; }
        }
        if (!any) return false;
        *age = g_camTime - best;
        return true;
    }
    // UPrimitiveComponent in the dump: reflected members everywhere except the gaps Pad_358[0x18], Pad_390[0x10], Pad_4FE[0x1A].
    // LastSubmitTime / LastRenderTime / LastRenderTimeOnScreen are NOT reflected (not in the dump) -> the 12 bytes of the triple
    // must lie inside one of these gaps.  This replaces the blind search over 0x200..0x558.
    inline bool InGap(int off) { return (off >= 0x358 && off + 12 <= 0x370) || (off >= 0x390 && off + 12 <= 0x3A0) || (off >= 0x500 && off + 12 <= 0x518); }
    inline void Calibrate(const EspPlayerCache& c, uintptr_t me, double now) {
        GameData::Off& o = GameData::O();
        if (g_ready) return;
        if (o.SMC_LastRender) { g_off = (int)o.SMC_LastRender; g_ready = true; EspLog("VIS: LastRenderTime offset 0x%x (manual)", (unsigned)g_off); return; }
        if (now < g_next || !(g_camTime > 1.f)) return;
        g_next = now + 0.1;
        if (g_since == 0) g_since = now;
        static float buf[NK];
        const float t = g_camTime;
        for (int i = -1; i < c.n; i++) {                       // i = -1: our own character
            const uintptr_t a = i < 0 ? me : c.obj[i];
            if (!a) continue;
            uintptr_t m[3]; const int nm = Meshes(a, m);
            for (int j = 0; j < nm; j++) {
                if (!Rd(m[j] + VFROM, buf, sizeof(buf))) continue;
                g_samples++;
                for (int k = 0; k < NK; k++) {
                    const float v = buf[k];
                    if (!EspFin(v)) continue;
                    g_n[k]++;
                    const float d = t - v;
                    if (v == -1000.f || (v > 1.f && d > 1.f)) g_stale[k]++;      // never rendered / rendered long ago
                    else if (v > 1.f && d < -0.3f)           g_future[k]++;     // later than "now": cannot be a render time
                    else if (v > 1.f && d <= 0.2f)           g_recent[k]++;     // rendered just now
                }
            }
        }
        if (g_samples < 120 || now - g_since < 3.0) return;
        auto timeLike = [&](int x) {
            return g_n[x] >= 100 && g_future[x] * 50u <= g_n[x] && (g_recent[x] + g_stale[x]) * 10u >= g_n[x] * 8u;
        };
        int best = -1; float bestScore = 0.f;
        for (int k = 0; k + 2 < NK; k++) {                     // triple (k, k+1, k+2) -> k+1 = LastRenderTime
            if (!InGap(VFROM + k * 4)) continue;                // only the unreflected gaps of the dump
            const int r = k + 1;
            if (!timeLike(k) || !timeLike(r) || !timeLike(k + 2)) continue;
            const float fr = (float)g_recent[r] / (float)g_n[r], fs = (float)g_stale[r] / (float)g_n[r];
            if (fr < 0.10f || fs < 0.10f) continue;            // must be sometimes "now" AND sometimes old
            const float sc = fminf(fr, fs);
            if (sc > bestScore) { bestScore = sc; best = r; }
        }
        if (best >= 0) {
            g_off = VFROM + best * 4; g_ready = true;
            EspLog("VIS: LastRenderTime offset 0x%x  (now %u%%, old %u%% of %u samples)", (unsigned)g_off,
                   (unsigned)(100u * g_recent[best] / g_n[best]), (unsigned)(100u * g_stale[best] / g_n[best]), (unsigned)g_n[best]);
        } else if (now - g_since > 20.0) {
            EspLog("WARN VIS: LastRenderTime not found after %d mesh samples (occlusion culling off, or no enemy ever hidden). Retrying", g_samples);
            ResetStats();
        }
    }
}

// อ่านข้อมูลเกม -> เติม EspFrame
//   GEngine -> GameViewport -> GameInstance -> LocalPlayers[0] -> PlayerController -> PlayerCameraManager (POV)
//   GEngine -> GameViewport -> World -> PersistentLevel -> Actors  (กรองเฉพาะ ASGBaseCharacter)
//   ต้องเรียกจากเธรดหลัก (drawInMTKView = main thread ตรงตามนี้อยู่แล้ว)
inline bool EspFetch(EspFrame& f) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    EspDbg& d = D();
    EspCrumb::Init();
    struct Idle { ~Idle() { EspCrumb::Set("idle"); } } idleGuard;     // ออกจากฟังก์ชันปกติ = "idle"
    f.count = 0; d.frames++; d.drawn = 0;
    d.fStale = d.fLocal = d.fDead = d.fZero = d.fTeam = d.fOff = 0;
    d.bonesReal = d.bonesWant = 0;
    const bool dbg = E().dbgOn;
    const double t0 = dbg ? EspNowMs() : 0.0;
    auto fail = [&](int st) -> bool { EspSetStage(st); if (dbg) d.fetchMs = EspNowMs() - t0; return false; };

    EspCrumb::Set("module base");
    if (!GameData::Base()) return fail(ES_NOBASE);

    for (int i = 0; i < 6; i++) d.chain[i] = false;
    EspCrumb::Set("read GEngine chain");
    uintptr_t eng  = Ptr(GameData::A(o.GEngine));            d.eng   = eng;   d.chain[0] = eng != 0;
    uintptr_t view = eng  ? Ptr(eng + o.Eng_GameViewport) : 0; d.view  = view;  d.chain[1] = view != 0;
    uintptr_t world= view ? Ptr(view + o.GVC_World) : 0;       d.world = world; d.chain[2] = world != 0;
    uintptr_t level= world ? Ptr(world + o.World_Level) : 0;   d.level = level; d.chain[3] = level != 0;
    uintptr_t gi   = view ? Ptr(view + o.GVC_GameInstance) : 0;
    if (!gi && world) gi = Ptr(world + o.World_GameInst);
    uintptr_t lp0  = gi ? Ptr(Ptr(gi + o.GI_LocalPlayers)) : 0;
    uintptr_t pc   = lp0 ? Ptr(lp0 + o.LP_Controller) : 0;     d.pc    = pc;    d.chain[4] = pc != 0;
    if (!pc) return fail(ES_NOME);
    if (!level) return fail(ES_NOCLASS);
    uintptr_t cm = Ptr(pc + o.PC_CameraMgr);                   d.cam   = cm;    d.chain[5] = cm != 0;
    if (!cm) return fail(ES_NOCAM);

    EspCrumb::Set("read camera POV", -1, cm);
    uint8_t pov[0x28];
    if (!Rd(cm + o.PCM_CameraCache + o.CC_POV, pov, sizeof(pov))) return fail(ES_NOCAM);
    float camPos[3], camRot[3], fov;
    memcpy(camPos, pov + o.POV_Location, 12); memcpy(camRot, pov + o.POV_Rotation, 12); memcpy(&fov, pov + o.POV_FOV, 4);
    memcpy(d.camPos, camPos, 12); memcpy(d.camRot, camRot, 12); d.camFov = fov;
    ImGuiIO& io = ImGui::GetIO();
    const float W = io.DisplaySize.x, H = io.DisplaySize.y;
    d.pw = (int)W; d.ph = (int)H;
    if (!(fov > 10.f && fov < 170.f) || W <= 0.f || H <= 0.f || !EspFin(camPos[0]) || !EspFin(camRot[1])) return fail(ES_BADSCREEN);

    EspVis::g_camTime = Get<float>(cm + o.PCM_CameraCache + o.CC_TimeStamp, 0.f);
    EspVis::g_vis = EspVis::g_hid = 0;
    uintptr_t me = Ptr(pc + o.PC_AckPawn);                     // ตัวละครของเรา (อาจเป็น 0 ตอนสังเกตการณ์ / ตาย)
    d.me = me;

    if (me) EspObj::Step(Ptr(me + o.U_Class), 2000);
    static EspPlayerCache cache;
    double now = ImGui::GetTime();
    bool scannedNow = false;
    if (now >= cache.nextScan) {
        EspSelfTestRva();
        EspScanActors(cache, me, level, world);
        cache.nextScan = now + kEspRescanSec;
        scannedNow = true;
    }

    if (me && (E().tpp || E().spin || E().wskin)) EspChams::Local(me, now);
    if ((E().aim.on && E().aim.wallCheck) || E().behindWall) EspVis::Calibrate(cache, me, now);   // finds the render-time offset (a few seconds in a match)

    // ตำแหน่ง / ทิศของเรา
    float mp[3] = { camPos[0], camPos[1], camPos[2] };
    d.myToCam = -1.f;
    if (me) {
        EspCrumb::Set("read my position", -1, me);
        uintptr_t root = Ptr(me + o.A_RootComp);
        float v[3];
        if (root && Rd(root + o.SC_RelLocation, v, 12) && EspFin(v[0]) && EspFin(v[1]) && EspFin(v[2])) {
            mp[0] = v[0]; mp[1] = v[1]; mp[2] = v[2];
            float cx = camPos[0] - v[0], cy = camPos[1] - v[1], cz = camPos[2] - v[2];
            d.myToCam = sqrtf(cx * cx + cy * cy + cz * cz) / 100.f;
        }
        d.myTeam = (long long)Get<int>(me + o.SG_CampID, 0);
        if (scannedNow) {                                          // HP + ชื่อของเรา (ไว้เช็ค layout)
            uintptr_t attr = Ptr(Ptr(me + o.SG_ASC) + o.ASC_AttrBasic);
            d.myHp    = attr ? Get<float>(attr + o.AB_Health + o.Attr_Current, -1.f) : -1.f;
            d.myMaxHp = attr ? Get<float>(attr + o.AB_MaxHealth + o.Attr_Current, -1.f) : -1.f;
            uintptr_t ps = Ptr(me + o.Pawn_PlayerState);
            d.myName[0] = 0;
            if (ps) { FStr(ps + o.CVPS_DisplayName, d.myName, sizeof(d.myName)); if (!d.myName[0]) FStr(ps + o.PS_NamePrivate, d.myName, sizeof(d.myName)); }
        }
    }
    d.myPos[0] = mp[0]; d.myPos[1] = mp[1]; d.myPos[2] = mp[2]; d.myYaw = camRot[1];
    const float myYaw = camRot[1];
    const float mr = myYaw * 0.01745329252f, ms = sinf(mr), mc = cosf(mr);

    for (int i = 0; i < cache.n; i++) {
        uintptr_t p = cache.obj[i];
        EspCrumb::Set("player: validate", i, p);
        if (Ptr(p + o.U_Class) != cache.cls[i]) {                  // actor ถูกทำลาย / ที่อยู่ถูกใช้ซ้ำ
            d.fStale++; cache.nextScan = 0;
            if (dbg && now >= d.nextStaleLog) { d.nextStaleLog = now + 2.0; EspLog("stale actor #%d obj=0x%lx (class changed) -> rescan", i, (unsigned long)p); }
            continue;
        }
        uint8_t rel = Get<uint8_t>(p + o.SG_CampRelation, 0);
        if (rel == o.Rel_Self) { d.fLocal++; continue; }
        if (E().chams) EspChams::Touch(p, cache.cls[i], rel, now);

        EspCrumb::Set("player: read hp", i, p);
        uintptr_t attr = Ptr(Ptr(p + o.SG_ASC) + o.ASC_AttrBasic);
        float hp = attr ? Get<float>(attr + o.AB_Health + o.Attr_Current, -1.f) : -1.f;
        float mhp = attr ? Get<float>(attr + o.AB_MaxHealth + o.Attr_Current, -1.f) : -1.f;
        if (!attr || hp < 0.f) { hp = 100.f; mhp = 100.f; }       // enemy attributes not replicated to us -> unknown health, treat as alive
        if (!(hp > 0.f)) { d.fDead++; continue; }                  // ตาย
        if (!(mhp >= 1.f) || mhp < hp) mhp = hp > 100.f ? hp : 100.f;

        EspCrumb::Set("player: read position", i, p);
        uintptr_t root = Ptr(p + o.A_RootComp);
        float t6[6];
        if (!root || !Rd(root + o.SC_RelLocation, t6, 24) || !EspFin(t6[0]) || !EspFin(t6[1]) || !EspFin(t6[2])) { d.fZero++; continue; }
        if (t6[0] == 0.f && t6[1] == 0.f && t6[2] == 0.f) { d.fZero++; continue; }   // ยังไม่ spawn
        float hh = kEspDefaultHalfHeight;
        { uintptr_t cap = Ptr(p + o.Char_Capsule); float h = cap ? Get<float>(cap + o.Cap_HalfHeight, 0.f) : 0.f; if (h > 10.f && h < 400.f) hh = h; }

        float dx = t6[0] - mp[0], dy = t6[1] - mp[1], dz = t6[2] - mp[2];
        float dist = sqrtf(dx * dx + dy * dy + dz * dz) * 0.01f;    // cm -> เมตร

        // เก็บ 32 ตัวที่ใกล้สุด
        EspEntity* en = nullptr;
        if (f.count < ESP_MAX_ENTS) en = &f.ents[f.count++];
        else {
            int far = 0;
            for (int k = 1; k < f.count; k++) if (f.ents[k].dist > f.ents[far].dist) far = k;
            if (f.ents[far].dist <= dist) continue;
            en = &f.ents[far];
        }
        *en = EspEntity();
        en->dist = dist;
        en->id = p;

        EspV3 sf = W2S(camPos, camRot, fov, W, H, EspV3{ t6[0], t6[1], t6[2] - hh });
        EspV3 sh = W2S(camPos, camRot, fov, W, H, EspV3{ t6[0], t6[1], t6[2] + hh });
        en->onScreen = (sf.z > 0.f && sh.z > 0.f && sf.x > -W * 0.2f && sf.x < W * 1.2f && sf.y > -H * 0.2f && sf.y < H * 1.2f);
        if (!en->onScreen) d.fOff++;
        en->feet = ImVec2(sf.x, sf.y);
        en->head = ImVec2(sh.x, sh.y);
        en->hasBones = false;                                       // ค่าเริ่มต้น = กระดูกจำลองจากกรอบ
        if (E().skeleton || E().aim.on) {
            d.bonesWant++;
            en->hasBones = EspRealBones(cache, i, root, t6, hh, camPos, camRot, fov, W, H, *en);
            if (en->hasBones) d.bonesReal++;
        }
        en->visible  = true; en->visKnown = false;                  // measured below once EspVis is calibrated
        if (EspVis::g_ready) {
            float age;
            if (EspVis::Age(p, &age)) {
                en->visKnown = true; en->visible = age <= E().aim.visTol;
                if (en->visible) EspVis::g_vis++; else EspVis::g_hid++;
            }
        }

        en->hp = hp; en->maxHp = mhp;
        strlcpy(en->name, cache.name[i], sizeof(en->name));
        strlcpy(en->weapon, cache.weapon[i], sizeof(en->weapon));
        en->isTeam = (rel == o.Rel_Team);
        if (en->isTeam) d.fTeam++;

        // เรดาร์: (ขวา, หน้า) เมตร เทียบทิศที่กล้องหัน  (UE: x หน้า, y ขวา เมื่อ yaw = 0)
        en->rel = ImVec2((-dx * ms + dy * mc) * 0.01f, (dx * mc + dy * ms) * 0.01f);
        en->yaw = t6[4] - myYaw;                                    // t6[3..5] = Pitch, Yaw, Roll ของ actor
    }

    if (E().chams) EspChams::Sweep(now);
    d.drawn = f.count;
    if (scannedNow && f.count > 0) {                                // สรุปตัวละครที่ใกล้สุดไว้ดูใน DEBUG
        const EspEntity& e0 = f.ents[0];
        snprintf(d.firstEnt, sizeof(d.firstEnt), "\"%s\" hp %.0f/%.0f  %.0fm  screen(%.0f,%.0f)%s", e0.name, e0.hp, e0.maxHp, e0.dist, e0.feet.x, e0.feet.y, e0.onScreen ? "" : " off-screen");
    } else if (f.count == 0) d.firstEnt[0] = 0;

    int st = f.count > 0 ? ES_OK : (cache.n == 0 ? ES_NOPLAYERS : ES_FILTERED);
    if (st == ES_OK) d.okFrames++;
    EspSetStage(st);
    if (dbg) d.fetchMs = EspNowMs() - t0;
    return f.count > 0;
}

// ---- รายงาน (คัดลอก/บันทึกแล้วส่งต่อได้) ----------------------------------------
inline void EspAp(std::string& s, const char* fmt, ...) __attribute__((format(printf, 2, 3)));
inline void EspAp(std::string& s, const char* fmt, ...) {
    char b[512];
    va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof(b), fmt, ap); va_end(ap);
    s += b;
}
inline std::atomic<long> g_mtlErrCode{0};                      // รหัส error ล่าสุดของ Metal command buffer ของเมนูเรา (0 = ไม่มี)
inline std::atomic<int>  g_mtlErrN{0};                          // จำนวนครั้งที่ command buffer ของเมนูเรา error


// EspFire globals declared early so EspReport() can read them (full Read/Held below).
namespace EspFire {
    inline bool   g_ok = false;
    inline bool   g_firing = false;
    inline int    g_bullets = -1;
    inline int    g_weaponId = 0;
    inline double g_lastFire = -100.0;
    inline long long g_reads = 0, g_fails = 0;
}

inline std::string EspReport() {
    EspDbg& d = D(); EspCfg& e = E(); GameData::Off& o = GameData::O();
    std::string s;
    EspAp(s, "=== ESP debug report (CodeV 1.26.0 / UE 4.26) ===\n");
    EspAp(s, "uptime %.1fs  frames %lld  okFrames %lld\n", ImGui::GetTime(), d.frames, d.okFrames);
    EspAp(s, "stage: %s (%d)\n", EspStageName(d.stage), d.stage);
    EspAp(s, "demo=%d dbgOn=%d  kModule=%s fallbackMain=%d\n", (int)e.demo, (int)e.dbgOn, GameData::kModule, (int)GameData::kModuleFallbackMain);
    EspAp(s, "image: %s\n", GameData::g_baseImage[0] ? GameData::g_baseImage : "(none)");
    EspAp(s, "base 0x%lx  machMagic %s  __TEXT size 0x%lx\n", (unsigned long)GameData::Base(), d.machOk ? "OK" : "BAD", d.textSize);
    EspAp(s, "overlay Metal errors: %d  (last code %ld)\n", g_mtlErrN.load(), g_mtlErrCode.load());
    EspAp(s, "read: vm_read fail=%lld viaRegion=%lld lastKr=%d\n", EspMem::g_rdFail, EspMem::g_rdViaRegion, EspMem::g_lastKr);
    EspAp(s, "GEngine RVA 0x%lx -> 0x%lx\n", (unsigned long)o.GEngine, (unsigned long)GameData::A(o.GEngine));
    static const char* cn[6] = { "GEngine", "GameViewport", "World", "PersistentLevel", "PlayerController", "CameraManager" };
    const uintptr_t cv[6] = { d.eng, d.view, d.world, d.level, d.pc, d.cam };
    for (int i = 0; i < 6; i++) EspAp(s, "chain %-16s 0x%lx  %s\n", cn[i], (unsigned long)cv[i], d.chain[i] ? "ok" : "NULL");
    EspAp(s, "my pawn 0x%lx  actors data 0x%lx  actor count %d  screen %dx%d\n", (unsigned long)d.me, (unsigned long)d.actors, d.actorCount, d.pw, d.ph);
    EspAp(s, "camera pos (%.0f, %.0f, %.0f)  rot (pitch %.1f, yaw %.1f, roll %.1f)  fov %.1f\n", d.camPos[0], d.camPos[1], d.camPos[2], d.camRot[0], d.camRot[1], d.camRot[2], d.camFov);
    EspAp(s, "layout: Level_Actors=0x%lx PC_AckPawn=0x%lx PC_CameraMgr=0x%lx PCM_CameraCache=0x%lx SC_RelLocation=0x%lx SG_ASC=0x%lx AB_Health=0x%lx\n",
          (unsigned long)o.Level_Actors, (unsigned long)o.PC_AckPawn, (unsigned long)o.PC_CameraMgr, (unsigned long)o.PCM_CameraCache,
          (unsigned long)o.SC_RelLocation, (unsigned long)o.SG_ASC, (unsigned long)o.AB_Health);
    EspAp(s, "scan: actors=%d characters=%d notCharacter=%d null=%d  %.2fms (last %.1fs ago)\n", d.scanned, d.cached, d.sSkipClass, d.sSkipNull, d.scanMs, ImGui::GetTime() - d.lastScanAt);
    EspAp(s, "names (FNamePool): %s   skeleton maps ready for %d characters   real bones in use %d / %d\n", d.namesOk ? "OK" : "not ready", d.bmReady, d.bonesReal, d.bonesWant);
    EspAp(s, "fire state: %s  firing %d  clip %d  weapon id %d  reads %lld  fails %lld\n", EspFire::g_ok ? "readable" : "NOT readable", (int)EspFire::g_firing, EspFire::g_bullets, EspFire::g_weaponId, EspFire::g_reads, EspFire::g_fails);
    EspAp(s, "wall check: %s  LastRenderTime off 0x%x  samples %d  visible %d hidden %d  camTime %.1f\n", EspVis::g_ready ? "ready" : "not ready", (unsigned)(EspVis::g_off < 0 ? 0 : EspVis::g_off), EspVis::g_samples, EspVis::g_vis, EspVis::g_hid, EspVis::g_camTime);
    EspAp(s, "frame: drawn=%d stale=%d local=%d dead=%d zeroPos=%d team=%d offscreen=%d  fetch %.2fms\n", d.drawn, d.fStale, d.fLocal, d.fDead, d.fZero, d.fTeam, d.fOff, d.fetchMs);
    EspAp(s, "me: \"%s\" hp %.0f/%.0f camp %lld pos(%.0f, %.0f, %.0f)\n", d.myName, d.myHp, d.myMaxHp, d.myTeam, d.myPos[0], d.myPos[1], d.myPos[2]);
    if (d.myToCam >= 0.f) EspAp(s, "my pawn -> camera distance %.1f m  %s\n", d.myToCam, d.myToCam > 30.f ? "<== too far: RootComponent/RelativeLocation or camera offset wrong" : "(plausible)");
    if (d.firstEnt[0]) EspAp(s, "nearest: %s\n", d.firstEnt);
    if (EspCrumb::prev[0]) EspAp(s, "previous run last step: %s (player #%d obj 0x%llx)%s\n", EspCrumb::prev, EspCrumb::prevIdx, EspCrumb::prevObj, EspCrumb::PrevCrashed() ? "   <== stopped here" : "");
    EspAp(s, "--- log (%d) ---\n", d.logCount);
    for (int i = 0; i < d.logCount; i++) { s += EspLogLine(i); s += "\n"; }
    return s;
}

inline const char* g_dbgToast = nullptr;
inline double g_dbgToastUntil = 0;
inline void EspToast(const char* t) { g_dbgToast = t; g_dbgToastUntil = ImGui::GetTime() + 2.5; }

inline void EspReportCopy() {
    std::string r = EspReport();
    [UIPasteboard generalPasteboard].string = [NSString stringWithUTF8String:r.c_str()] ?: @"";
    EspToast(Tr(DB_COPIED));
}
inline void EspReportSave() {
    std::string r = EspReport();
    NSString* dir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* path = [dir stringByAppendingPathComponent:@"ArssEspDebug.txt"];
    NSString* txt = [NSString stringWithUTF8String:r.c_str()] ?: @"";
    BOOL ok = dir && [txt writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    EspToast(ok ? Tr(DB_SAVED) : Tr(DB_SAVEFAIL));
}

// หน้าจอ: ข้อความสั้น ๆ มุมซ้าย (เปิดจากสวิตช์ "แสดงดีบักบนจอ")
inline void EspDbgOverlay() {
    EspDbg& d = D();
    ImDrawList* dl = ImGui::GetBackgroundDrawList();
    ImGuiIO& io = ImGui::GetIO();
    char l[5][128];
    snprintf(l[0], 128, "ESP: %s", EspStageName(d.stage));
    snprintf(l[1], 128, "characters %d  drawn %d  actors %d", d.cached, d.drawn, d.scanned);
    snprintf(l[2], 128, "dead %d  zero %d  team %d  off %d  stale %d", d.fDead, d.fZero, d.fTeam, d.fOff, d.fStale);
    snprintf(l[3], 128, "fetch %.2fms  scan %.2fms  base 0x%lx", d.fetchMs, d.scanMs, (unsigned long)GameData::Base());
    snprintf(l[4], 128, "me \"%s\" hp %.0f  (%.0f, %.0f, %.0f)", d.myName, d.myHp, d.myPos[0], d.myPos[1], d.myPos[2]);
    ImFont* font = ImGui::GetFont();
    float fs = ImGui::GetFontSize() * 0.70f, y = io.DisplaySize.y * 0.30f, x = U(10.f), wmax = 0.f;
    for (int i = 0; i < 5; i++) wmax = ImMax(wmax, font->CalcTextSizeA(fs, FLT_MAX, 0.f, l[i]).x);
    dl->AddRectFilled(ImVec2(x - 4, y - 3), ImVec2(x + wmax + 6, y + 5 * (fs + 2) + 3), IM_COL32(0, 0, 0, 140), 4.f);
    for (int i = 0; i < 5; i++)
        dl->AddText(font, fs, ImVec2(x, y + i * (fs + 2)), (i == 0 && d.stage != ES_OK) ? IM_COL32(255, 190, 90, 255) : IM_COL32(210, 235, 255, 255), l[i]);
}

// แผง DEBUG ในหน้า SETTINGS
inline void PageDebugPanel(float w) {
    EspCfg& e = E(); EspDbg& d = D();
    const ImVec4 white(0.93f, 0.93f, 0.97f, 1.f), bad(1.f, 0.45f, 0.40f, 1.f), warn(1.f, 0.78f, 0.35f, 1.f);
    BeginPanel(Tr(P_DEBUG), w);
    if (Check(Tr(DB_LOG), &e.dbgOn)) EspSave(e);
    if (Check(Tr(DB_SCREEN), &e.dbgScreen)) EspSave(e);
    if (Check(Tr(DB_READ), &e.readGame)) EspSave(e);
    if (!e.readGame) { ImGui::PushTextWrapPos(0.f); ImGui::TextColored(warn, "%s", Tr(DB_READOFF)); ImGui::PopTextWrapPos(); }

    ImGui::PushTextWrapPos(0.f);
    ImGui::TextColored(d.stage == ES_OK ? kOK : (d.stage == ES_NOTRUN ? kMuted : warn), "%s", EspStageName(d.stage));
    ImGui::PopTextWrapPos();

    char b[96];
    snprintf(b, sizeof(b), "0x%lx", (unsigned long)GameData::Base());
    InfoRow("base", b, GameData::Base() ? white : bad);
    InfoRow("mach-o", d.machOk ? "OK" : "check", d.machOk ? kOK : warn);
    int chainOk = 0; for (int i = 0; i < 6; i++) chainOk += d.chain[i] ? 1 : 0;
    snprintf(b, sizeof(b), "%d / 6", chainOk);
    InfoRow("engine chain", b, chainOk == 6 ? kOK : warn);
    snprintf(b, sizeof(b), "0x%lx", (unsigned long)d.me);
    InfoRow("my pawn", b, d.me ? white : warn);
    snprintf(b, sizeof(b), "0x%lx  fov %.0f", (unsigned long)d.cam, d.camFov);
    InfoRow("camera", b, d.cam ? white : warn);
    snprintf(b, sizeof(b), "%d", d.actorCount);
    InfoRow("level actors", b, d.actorCount > 0 ? kOK : warn);
    if (d.myToCam >= 0.f) {
        snprintf(b, sizeof(b), "%.1f m", d.myToCam);
        InfoRow("pawn-camera", b, d.myToCam <= 30.f ? kOK : warn);
    }
    snprintf(b, sizeof(b), "%d  (of %d)", d.cached, d.scanned);
    InfoRow("characters", b, white);
    snprintf(b, sizeof(b), "%d  dead %d  zero %d", d.drawn, d.fDead, d.fZero);
    InfoRow("drawn", b, white);
    InfoRow("names", d.namesOk ? "OK" : "not ready", d.namesOk ? kOK : kMuted);
    if (EspVis::g_ready || EspVis::g_samples > 0) {
        if (EspVis::g_ready) snprintf(b, sizeof(b), "0x%x  vis %d / hidden %d", (unsigned)EspVis::g_off, EspVis::g_vis, EspVis::g_hid);
        else                 snprintf(b, sizeof(b), "calibrating  (%d samples)", EspVis::g_samples);
        InfoRow("wall check", b, EspVis::g_ready ? kOK : warn);
    }
    if (d.bonesWant > 0) {
        snprintf(b, sizeof(b), "%d / %d%s", d.bonesReal, d.bonesWant, d.bonesReal == d.bonesWant ? "" : "  (rest = simulated)");
        InfoRow("real bones", b, d.bonesReal > 0 ? kOK : warn);
    }
    snprintf(b, sizeof(b), "%.2f ms", d.fetchMs);
    InfoRow("fetch", b, white);
    if (d.myName[0] || d.myHp != 0.f) {
        snprintf(b, sizeof(b), "%s  %.0f/%.0f", d.myName[0] ? d.myName : "(no name)", d.myHp, d.myMaxHp);
        InfoRow("me", b, d.myName[0] ? white : warn);
    }
    if (d.firstEnt[0]) { ImGui::PushTextWrapPos(0.f); ImGui::TextColored(kMuted, "%s", d.firstEnt); ImGui::PopTextWrapPos(); }

    if (EspCrumb::PrevCrashed()) {
        char c[200];
        snprintf(c, sizeof(c), "%s: %s (#%d)", Tr(DB_PREV), EspCrumb::prev, EspCrumb::prevIdx);
        ImGui::PushTextWrapPos(0.f); ImGui::TextColored(bad, "%s", c); ImGui::PopTextWrapPos();
    }

    ImGui::Spacing();
    if (ActionButton(Tr(DB_COPY), ImVec2(-1, U(32.f)))) EspReportCopy();
    if (ActionButton(Tr(DB_SAVE), ImVec2(-1, U(32.f)))) EspReportSave();
    if (ActionButton(Tr(DB_CLEAR), ImVec2(-1, U(32.f)))) EspLogClear();
    if (g_dbgToast && ImGui::GetTime() < g_dbgToastUntil) { ImGui::PushTextWrapPos(0.f); ImGui::TextColored(kOK, "%s", g_dbgToast); ImGui::PopTextWrapPos(); }

    if (d.logCount > 0) {                                           // log ล่าสุด 8 บรรทัด
        ImGui::Spacing();
        ImGui::SetWindowFontScale(0.78f);
        ImGui::PushTextWrapPos(0.f);
        int from = d.logCount > 8 ? d.logCount - 8 : 0;
        for (int i = from; i < d.logCount; i++) ImGui::TextColored(strstr(EspLogLine(i), "WARN") ? warn : kMuted, "%s", EspLogLine(i));
        ImGui::PopTextWrapPos();
        ImGui::SetWindowFontScale(1.0f);
    }
    ImGui::Spacing();
    NoteText(Tr(DB_NOTE));
    EndPanel();
}

// ---------------- MEMORY tab:  left = game-memory read / debug,  right = wall-check (render-time offset) ----------------
inline void PageMemory(float avail) {
    const ImVec4 white(0.93f, 0.93f, 0.97f, 1.f), warn(1.f, 0.78f, 0.35f, 1.f);
    TwoCols(avail,
        [&](float w) { PageDebugPanel(w); },
        [&](float w) {
            BeginPanel(Tr(P_W_CHECK), w);
            char b[96];
            if (EspVis::g_ready) {
                InfoRow(Tr(W_STATE), Tr(W_READY), kOK);
                snprintf(b, sizeof(b), "0x%x", (unsigned)EspVis::g_off);
                InfoRow(Tr(W_OFFSET), b, white);
                snprintf(b, sizeof(b), "%d / %d", EspVis::g_vis, EspVis::g_hid);
                InfoRow(Tr(W_VISHID), b, white);
            } else if (EspVis::g_samples > 0) {
                snprintf(b, sizeof(b), "%d", EspVis::g_samples);
                InfoRow(Tr(W_STATE), Tr(W_CALIB), warn);
                InfoRow(Tr(W_SAMPLES), b, white);
            } else {
                InfoRow(Tr(W_STATE), Tr(W_IDLE), kMuted);
            }
            if (ActionButton(Tr(W_RECAL), ImVec2(-1, U(32.f)))) {            // forget the offset and learn it again
                EspVis::g_ready = false; EspVis::g_off = -1; EspVis::g_next = 0; EspVis::ResetStats();
                EspLog("VIS: calibration restarted by user");
            }
            NoteText(Tr(W_NOTE));
            EndPanel();
        });
}

// ------------------------------------------------------------
//  D) RENDER  (ไม่ต้องแก้ - ทุกอย่างปรับได้จากแท็บ ESP)
// ------------------------------------------------------------
inline bool g_espActive = false;

inline ImU32 EspCol(int idx, float a) {
    static const ImU32 pal[5] = {
        IM_COL32(150, 110, 255, 255), IM_COL32(80, 200, 255, 255), IM_COL32(110, 235, 160, 255),
        IM_COL32(255, 120, 170, 255), IM_COL32(240, 240, 250, 255) };
    return (pal[idx % 5] & 0x00FFFFFFu) | ((ImU32)(255.f * ImClamp(a, 0.f, 1.f)) << 24);
}
inline ImU32 EspVisCol(bool visible, float a) {      // green = visible, red = behind a wall
    const ImU32 c = visible ? IM_COL32(70, 235, 110, 255) : IM_COL32(255, 70, 70, 255);
    return (c & 0x00FFFFFFu) | ((ImU32)(255.f * ImClamp(a, 0.f, 1.f)) << 24);
}
inline ImU32 EspHpCol(float t, float a) {            // แดง -> เหลือง -> เขียว
    ImVec4 lo(1.f, 0.35f, 0.35f, 1.f), mid(1.f, 0.80f, 0.30f, 1.f), hi(0.35f, 0.90f, 0.50f, 1.f);
    ImVec4 c = (t < 0.5f) ? ImLerp(lo, mid, t * 2.f) : ImLerp(mid, hi, (t - 0.5f) * 2.f);
    c.w = ImClamp(a, 0.f, 1.f);
    return ImGui::ColorConvertFloat4ToU32(c);
}
inline ImU32 EspShadow(ImU32 c) { return IM_COL32(0, 0, 0, (int)(((c >> 24) & 0xFF) * 0.55f)); }

inline void ELine(ImDrawList* dl, ImVec2 a, ImVec2 b, ImU32 c, float th) {
    if (E().shadow) dl->AddLine(a, b, EspShadow(c), th + U(1.6f));
    dl->AddLine(a, b, c, th);
}

inline void EBox(ImDrawList* dl, ImVec2 p0, ImVec2 p1, ImU32 c, float th, int style, float cornerLen) {
    bool sd = E().shadow;
    ImU32 sh = EspShadow(c);
    float w = p1.x - p0.x, h = p1.y - p0.y;
    if (style == 1) {                                 // Corner
        float L = ImMin(w, h) * cornerLen;
        const ImVec2 q[4][3] = {
            { ImVec2(p0.x, p0.y + L), ImVec2(p0.x, p0.y), ImVec2(p0.x + L, p0.y) },
            { ImVec2(p1.x - L, p0.y), ImVec2(p1.x, p0.y), ImVec2(p1.x, p0.y + L) },
            { ImVec2(p1.x, p1.y - L), ImVec2(p1.x, p1.y), ImVec2(p1.x - L, p1.y) },
            { ImVec2(p0.x + L, p1.y), ImVec2(p0.x, p1.y), ImVec2(p0.x, p1.y - L) } };
        if (sd) for (int i = 0; i < 4; i++) dl->AddPolyline(q[i], 3, sh, ImDrawFlags_None, th + U(1.6f));
        for (int i = 0; i < 4; i++) dl->AddPolyline(q[i], 3, c, ImDrawFlags_None, th);
    } else {                                          // Full (0) / Rounded (2)
        float r = (style == 2) ? U(6.f) : 0.f;
        if (sd) dl->AddRect(p0, p1, sh, r, 0, th + U(1.6f));
        dl->AddRect(p0, p1, c, r, 0, th);
    }
}

inline void EHealth(ImDrawList* dl, ImVec2 p0, ImVec2 p1, float t, float a, int side) {
    t = ImClamp(t, 0.f, 1.f);
    float w = U(2.6f), h = p1.y - p0.y;
    float x0 = (side == 0) ? p0.x - U(4.f) - w : p1.x + U(4.f), x1 = x0 + w;
    dl->AddRectFilled(ImVec2(x0 - 1, p0.y - 1), ImVec2(x1 + 1, p1.y + 1), IM_COL32(0, 0, 0, (int)(140 * a)), w);
    dl->AddRectFilled(ImVec2(x0, p1.y - h * t), ImVec2(x1, p1.y), EspHpCol(t, a), w);
}

// ป้ายข้อความเล็ก (above = วางเหนือ anchor / ไม่ใช่ = วางใต้)
inline void ELabel(ImDrawList* dl, ImVec2 anchor, const char* txt, ImU32 tc, float a, bool above) {
    if (!txt || !txt[0]) return;
    const EspCfg& e = E();
    ImFont* font = ImGui::GetFont();
    float fs = ImGui::GetFontSize() * e.textSize;
    ImVec2 ts = font->CalcTextSizeA(fs, FLT_MAX, 0.f, txt);
    float px = U(5.f), py = U(2.f);
    float y0 = above ? anchor.y - ts.y - py * 2.f : anchor.y;
    ImVec2 a0(anchor.x - ts.x * 0.5f - px, y0), a1(anchor.x + ts.x * 0.5f + px, y0 + ts.y + py * 2.f);
    if (e.textBg) {
        dl->AddRectFilled(a0, a1, IM_COL32(8, 8, 16, (int)(150 * a)), U(6.f));
    } else {                                          // ไม่มีพื้นหลัง -> เงาบางๆ ช่วยอ่านง่าย
        dl->AddText(font, fs, ImVec2(a0.x + px + 1.f, a0.y + py + 1.f), IM_COL32(0, 0, 0, (int)(180 * a)), txt);
    }
    dl->AddText(font, fs, ImVec2(a0.x + px, a0.y + py), tc, txt);
}

inline void ESkeleton(ImDrawList* dl, const EspEntity& en, ImU32 c, float th) {
    static const int pr[13][2] = { {0,1},{1,2},{2,3},{1,4},{4,5},{5,6},{1,7},{7,8},{8,9},{3,10},{10,11},{3,12},{12,13} };
    for (int i = 0; i < 13; i++) ELine(dl, en.bone[pr[i][0]], en.bone[pr[i][1]], c, th * 0.8f);
}

inline void EArrow(ImDrawList* dl, const EspEntity& en, ImU32 c) {   // ลูกศรขอบจอ (นอกจอ)
    ImGuiIO& io = ImGui::GetIO();
    ImVec2 ctr(io.DisplaySize.x * 0.5f, io.DisplaySize.y * 0.5f);
    ImVec2 d(en.rel.x, -en.rel.y);
    float l = sqrtf(d.x * d.x + d.y * d.y);
    if (l < 0.01f) return;
    d = ImVec2(d.x / l, d.y / l);
    ImVec2 p(ctr.x + d.x * io.DisplaySize.x * 0.36f, ctr.y + d.y * io.DisplaySize.y * 0.36f);
    ImVec2 n(-d.y, d.x);
    float s = U(8.f);
    dl->AddTriangleFilled(p + d * s, p - d * s * 0.6f + n * s * 0.7f, p - d * s * 0.6f - n * s * 0.7f, c);
}

inline void ERadar(ImDrawList* dl, const EspFrame& f, const EspCfg& e) {
    ImGuiIO& io = ImGui::GetIO();
    float A = e.opacity, r = U(58.f) * e.radarSize, m = U(14.f);
    ImVec2 c((e.radarPos & 1) ? io.DisplaySize.x - m - r : m + r,
             (e.radarPos & 2) ? io.DisplaySize.y - m - r : g_safeTop + m + r);
    dl->AddCircleFilled(c, r, IM_COL32(8, 8, 16, (int)(125 * A)), 48);
    dl->AddCircle(c, r, EspCol(e.color, 0.45f * A), 48, 1.f);
    dl->AddLine(ImVec2(c.x - r, c.y), ImVec2(c.x + r, c.y), IM_COL32(255, 255, 255, (int)(18 * A)));
    dl->AddLine(ImVec2(c.x, c.y - r), ImVec2(c.x, c.y + r), IM_COL32(255, 255, 255, (int)(18 * A)));
    dl->AddTriangleFilled(ImVec2(c.x, c.y - U(4.f)), ImVec2(c.x - U(3.f), c.y + U(3.f)),
                          ImVec2(c.x + U(3.f), c.y + U(3.f)), IM_COL32(255, 255, 255, (int)(220 * A)));
    float k = r / ImMax(e.radarRange, 1.f);
    for (int i = 0; i < f.count; i++) {
        const EspEntity& en = f.ents[i];
        if (en.isTeam) continue;
        ImVec2 v(en.rel.x * k, -en.rel.y * k);
        float l = sqrtf(v.x * v.x + v.y * v.y), a = A;
        if (l > r * 0.92f) { v = v * (r * 0.92f / l); a *= 0.5f; }   // นอกระยะ -> ติดขอบ จางลง
        ImVec2 p = c + v;
        ImU32 col = EspCol(e.color, a);
        dl->AddCircleFilled(p, U(2.8f), col);
        if (e.viewDir) {
            float rad = en.yaw * 0.01745329f;
            dl->AddLine(p, p + ImVec2(sinf(rad), -cosf(rad)) * U(7.f), col, 1.f);
        }
    }
}

inline void EspDemo(EspFrame& f) {                   // ข้อมูลจำลองไว้ดูหน้าตา
    ImGuiIO& io = ImGui::GetIO();
    float t = (float)ImGui::GetTime(), W = io.DisplaySize.x, H = io.DisplaySize.y;
    static const char* nm[6] = { "Player_01", "Shadow", "Rook", "Nova", "Ghost", "Viper" };
    static const char* wp[6] = { "AK47", "M4A1", "AWM", "MP5", "SCAR", "UMP" };
    f.count = 6;
    for (int i = 0; i < 6; i++) {
        EspEntity& en = f.ents[i];
        float ph = t * 0.35f + i * 1.05f;
        en.dist = 25.f + i * 38.f + 10.f * sinf(t * 0.5f + i);
        float h = ImClamp(9000.f / (en.dist + 40.f), 40.f, 160.f);
        float cx = W * (0.12f + 0.76f * (i + 0.5f) / 6.f) + sinf(ph) * W * 0.03f;
        float cy = H * 0.55f + cosf(ph * 1.3f) * H * 0.05f;
        en.head = ImVec2(cx, cy - h * 0.5f);
        en.feet = ImVec2(cx, cy + h * 0.5f);
        snprintf(en.name, sizeof(en.name), "%s", nm[i]);
        snprintf(en.weapon, sizeof(en.weapon), "%s", wp[i]);
        en.maxHp = 100.f;
        en.hp = 20.f + 80.f * (0.5f + 0.5f * sinf(t * 0.4f + i * 1.7f));
        en.visible = (i % 3 != 2);
        en.isTeam = false;
        en.onScreen = (i != 5);
        en.rel = ImVec2(sinf(ph) * en.dist, cosf(ph) * en.dist);
        en.yaw = t * 40.f + i * 60.f;
        en.hasBones = false;
    }
}

// เรียกทุกเฟรมจาก Draw()  (วาดบน background draw list = อยู่หลังเมนู)
// ===== AimCore (รวมจาก AimCore.h) =====
// ============================================================
//  AimCore.h  -  aimbot for the ESP overlay (CodeV 1.26.0, Unreal Engine 4.26, arm64)
//
//  Included INSIDE namespace ArssMenu from EspCore.h, right before DrawEsp().
//  Uses the data EspFetch() already collects (enemy screen positions, bones, camera POV), picks a target and
//  turns the local PlayerController's ControlRotation toward it.
//
//  Flow per frame:   EspFetch()  ->  AimFrame(f)  ->  [ESP drawing]
//    1. activation   : always, or only while you are pressing fire (the fire button is learned automatically)
//    2. candidates   : enemies only, alive, on screen, within max distance, aim bone inside the FOV circle
//    3. target       : priority (crosshair / distance / health), optional sticky lock
//    4. solve        : screen pixel of the aim bone -> world pitch/yaw (AimMath::AnglesFromScreen)
//    5. apply        : step = remaining angle * smoothing, capped by max turn speed, added to ControlRotation
//
//  Offsets: only GameData::Off::AC_ControlRotation is new (taken from the same dump, see EspCore.h section B).
//  Not in this build of the tool (no data for it): visibility / wall check, target velocity prediction, recoil.
// ============================================================
enum AimStatus {
    AIMST_OFF = 0, AIMST_NODATA, AIMST_MENU, AIMST_IDLE, AIMST_NONE, AIMST_LOCK, AIMST_NOCTRL, AIMST_LINK, AIMST_NOVIS, AIMST_NOFIRE, AIMST_COUNT
};

struct AimState {
    unsigned long long lastFrames = 0;    // D().frames at the previous AimFrame (to know if EspFetch ran this frame)
    uintptr_t lockId = 0;                 // actor pointer of the locked target (0 = none)
    int       status = AIMST_OFF;
    bool      held = false;
    char      targetName[24] = "";
    float     err = 0.f;                  // angle (degrees) between the view and the target before the step
    float     linkDelta = 0.f;            // |ControlRotation - camera rotation| in degrees (should be small)
    long long writes = 0;                 // number of rotation writes since the game started
};
inline AimState g_aim;

// ---- EspFire: REAL fire state read from the game (no guessing, no touch heuristics) ---------------------------------
//   ACVPlayerCharacter::WeaponPackComp -> UCVWeaponPackComponent::WeaponMap (TMap<uint8, UCVWeaponWrapper*>)
//   -> the wrapper whose WeaponID equals the weapon we hold (ASGBaseCharacter::CachedCurWeapon)  ->  bIsFire / bIsScopeFire,
//   BulletInClip.  Offsets: CppSDK/SDK/CodeV_classes.hpp of the dump.  Plain memory reads: no hook, no game call.
namespace EspFire {
    // g_ok / g_firing / g_bullets / g_weaponId / g_lastFire / g_reads / g_fails declared above (before EspReport)
    constexpr double kHold = 0.12;              // keeps the lock across the short gap between two shots of an automatic weapon
    inline bool Read(uintptr_t me) {
        using namespace EspMem; GameData::Off& o = GameData::O();
        const uintptr_t pack = Ptr(me + o.CV_WeaponPack);
        const uintptr_t cur  = Ptr(me + o.SG_CurWeapon);
        if (!pack || !cur) return false;
        const int32_t curId = Get<int32_t>(cur + o.BW_WeaponID, 0);
        if (curId <= 0) return false;
        const uintptr_t map  = pack + o.WPC_WeaponMap;
        const uintptr_t data = Ptr(map);
        const int32_t   num  = Get<int32_t>(map + 8, -1);
        if (!data || num <= 0 || num > 64) return false;
        for (int i = 0; i < num; i++) {
            const uint32_t bits = Get<uint32_t>(map + 0x10 + (uintptr_t)(i / 32) * 4, 0);    // TSparseArray AllocationFlags (inline part)
            if (i < 128 && !((bits >> (i & 31)) & 1u)) continue;                              // free slot
            const uintptr_t el  = data + (uintptr_t)i * 24;                                   // TSetElement<TPair<uint8, ptr>> = 24 bytes
            const uint8_t   key = Get<uint8_t>(el, 0xFF);
            const uintptr_t w   = Ptr(el + 8);
            if (!w) continue;
            if (Get<uint8_t>(w + o.WW_SlotID, 0xFE) != key) continue;
            if (Get<int32_t>(w + o.WW_WeaponID, 0) != curId) continue;
            const uint8_t sh = Get<uint8_t>(w + o.WW_IsShootWeapon, 2), f = Get<uint8_t>(w + o.WW_IsFire, 2), sf = Get<uint8_t>(w + o.WW_IsScopeFire, 2);
            if (sh > 1 || f > 1 || sf > 1) continue;                                          // not a bool -> not a wrapper
            g_bullets  = Get<int32_t>(w + o.WW_BulletInClip, -1);
            g_weaponId = curId;
            g_firing   = sh && (f || sf) && g_bullets != 0;                                   // shooting weapon, fire flag set, ammo in the clip
            return true;
        }
        return false;
    }
    // true while you are firing (plus a short hold).  g_ok tells whether the state could be read at all.
    inline bool Held(uintptr_t me, double now) {
        static int sLast = -1;
        g_reads++;
        const bool ok = me && Read(me);
        if (!ok) { g_fails++; g_ok = false; g_firing = false; }
        else     { g_ok = true; if (g_firing) g_lastFire = now; }
        if ((int)g_ok != sLast) { sLast = (int)g_ok; EspLog(g_ok ? "FIRE: state readable (weapon id %d, clip %d)" : "WARN FIRE: cannot read the fire state (weapon pack / wrapper not found)", g_weaponId, g_bullets); }
        return g_ok && (now - g_lastFire < kHold);
    }
}

// Called once per frame from DrawEsp(), AFTER EspFetch(), also when nothing is visible (draws button / circle).
inline void AimFrame(EspFrame& f) {
    EspCfg& e = E();
    const AimCfg& a = e.aim;
    AimState& st = g_aim;
    st.targetName[0] = 0; st.err = 0.f;
    if (!a.on || e.demo) { st.status = AIMST_OFF; st.lockId = 0; st.held = false; return; }

    using namespace EspMem;
    GameData::Off& o = GameData::O();
    EspDbg& d = D();
    ImGuiIO& io = ImGui::GetIO();
    const float W = io.DisplaySize.x, H = io.DisplaySize.y;

    st.held = (a.mode == 1) ? EspFire::Held(D().me, ImGui::GetTime()) : true;      // "while firing" = real fire flag of the weapon in our hands, or always

    // EspFetch must have run THIS frame and must have reached a valid camera
    const bool fresh = (unsigned long long)d.frames != st.lastFrames;
    st.lastFrames = (unsigned long long)d.frames;
    const bool camOk = d.stage == ES_OK || d.stage == ES_NOPLAYERS || d.stage == ES_FILTERED;
    if (!fresh || !camOk || !(W > 0.f) || !(H > 0.f) || !(d.camFov > 10.f && d.camFov < 170.f)) { st.status = AIMST_NODATA; st.lockId = 0; return; }

    ImDrawList* bg = ImGui::GetBackgroundDrawList();
    const float cx = W * 0.5f, cy = H * 0.5f;
    const float radius = AimMath::FocalPx(W, d.camFov) * tanf(ImClamp(a.fov, 0.5f, 60.f) * AimMath::kD2R);
    if (a.drawFov) bg->AddCircle(ImVec2(cx, cy), radius, EspCol(e.color, 0.55f), 64, U(1.2f));

    if (S().open)   { st.status = AIMST_MENU; st.lockId = 0; return; }         // never steer while the menu is open
    if (a.mode == 1 && d.me && !EspFire::g_ok) { st.status = AIMST_NOFIRE; st.lockId = 0; return; }   // fire state unreadable: do not steer on a guess
    if (!st.held)   { st.status = AIMST_IDLE; st.lockId = 0; return; }
    if (!d.me || !d.pc) { st.status = AIMST_NOCTRL; st.lockId = 0; return; }    // dead / spectating / no controller
    if (a.wallCheck && !EspVis::g_ready) { st.status = AIMST_NOVIS; st.lockId = 0; return; }   // wall check still calibrating: do not steer blind

    // ---- candidates ----
    const int bi = ImClamp(a.bone, 0, 3);
    AimMath::Cand c[ESP_MAX_ENTS];
    const int n = ImMin(f.count, (int)ESP_MAX_ENTS);
    for (int i = 0; i < n; i++) {
        EspEntity& en = f.ents[i];
        if (en.isTeam || !en.onScreen || !(en.hp > 0.f) || en.dist > a.maxDist) continue;
        if (a.wallCheck && (!en.visKnown || !en.visible)) continue;           // behind a wall (or not measurable) -> not a target
        if (!en.hasBones) EspBonesFromBox(en);                                  // approximate bones from the box
        const ImVec2 p = en.bone[bi];
        if (!AimMath::Fin(p.x) || !AimMath::Fin(p.y) || p.x < 0.f || p.x > W || p.y < 0.f || p.y > H) continue;
        c[i].valid = true; c[i].sx = p.x; c[i].sy = p.y; c[i].dist = en.dist; c[i].hp = en.hp; c[i].id = en.id;
    }
    const int pick = AimMath::Pick(c, n, cx, cy, radius, a.priority, st.lockId, a.sticky);
    if (pick < 0) { st.status = AIMST_NONE; st.lockId = 0; return; }
    st.lockId = c[pick].id;
    strlcpy(st.targetName, f.ents[pick].name, sizeof(st.targetName));

    // ---- solve ----
    float tp, ty;
    if (!AimMath::AnglesFromScreen(d.camRot, d.camFov, W, H, c[pick].sx, c[pick].sy, tp, ty)) { st.status = AIMST_NONE; return; }
    float dp = AimMath::NormAxis(tp - AimMath::NormAxis(d.camRot[0]));
    float dy = AimMath::NormAxis(ty - AimMath::NormAxis(d.camRot[1]));
    if (a.yawOnly) dp = 0.f;
    st.err = sqrtf(dp * dp + dy * dy);

    if (a.drawTarget) {
        const ImU32 col = EspCol(e.color, 0.95f);
        bg->AddLine(ImVec2(cx, cy), ImVec2(c[pick].sx, c[pick].sy), EspCol(e.color, 0.45f), U(1.1f));
        bg->AddCircle(ImVec2(c[pick].sx, c[pick].sy), U(7.f), col, 20, U(1.6f));
    }

    // ---- read the current view rotation of the local controller (pc was read this frame by EspFetch) ----
    const uintptr_t crA = d.pc + o.AC_ControlRotation;
    float cr[3];
    if ((crA & 7u) != 0 || !Rd(crA, cr, sizeof(cr)) || !AimMath::Fin(cr[0]) || !AimMath::Fin(cr[1]) || !AimMath::Fin(cr[2])) { st.status = AIMST_NOCTRL; return; }
    st.linkDelta = fmaxf(fabsf(AimMath::NormAxis(cr[1] - d.camRot[1])), fabsf(AimMath::NormAxis(cr[0] - d.camRot[0])));
    if (st.linkDelta > 60.f) { st.status = AIMST_LINK; return; }                // ControlRotation is not what the camera uses

    // ---- step ----
    const float alpha = AimMath::StepAlpha(a.smooth, io.DeltaTime);
    float sp = dp * alpha, sy = dy * alpha;
    AimMath::LimitStep(sp, sy, ImMax(a.maxSpeed, 10.f) * ImClamp(io.DeltaTime, 0.001f, 0.1f));
    if (fabsf(sp) < 0.002f && fabsf(sy) < 0.002f) { st.status = AIMST_LOCK; return; }   // already on target

    float np, ny;
    AimMath::ApplyStep(cr[0], cr[1], sp, sy, np, ny);
    if (!AimMath::Fin(np) || !AimMath::Fin(ny)) { st.status = AIMST_NOCTRL; return; }

    // Pitch (+0) and Yaw (+4) of FRotator are written with ONE aligned 8-byte store: the game thread can never see a
    // half-updated pair.  Roll (+8) is left alone.  The address was just read successfully (and is 8-aligned).
    uint64_t packed;
    memcpy(&packed, &np, 4); memcpy((uint8_t*)&packed + 4, &ny, 4);
    EspCrumb::Set("aim: write ControlRotation", -1, d.pc);
    __atomic_store_n((uint64_t*)crA, packed, __ATOMIC_RELAXED);
    EspCrumb::Set("idle");
    st.writes++;
    st.status = AIMST_LOCK;
}

// ---- AIM tab ---------------------------------------------------------------------------------------------
inline void PageAim(float avail) {
    EspCfg& e = E();
    AimCfg& a = e.aim;
    const char* modeItems[2]  = { Tr(AIM_O_ALWAYS), Tr(AIM_O_HOLD) };
    const char* boneItems[4]  = { Tr(AIM_O_HEAD), Tr(AIM_O_NECK), Tr(AIM_O_CHEST), Tr(AIM_O_PELVIS) };
    const char* prioItems[3]  = { Tr(AIM_O_CROSS), Tr(AIM_O_DIST), Tr(AIM_O_HP) };
    static const StrId statusTxt[AIMST_COUNT] = { AIM_ST_OFF, AIM_ST_NODATA, AIM_ST_MENU, AIM_ST_IDLE, AIM_ST_NONE, AIM_ST_LOCK, AIM_ST_NOCTRL, AIM_ST_LINK, AIM_ST_NOVIS, AIM_ST_NOFIRE };
    TwoCols(avail,
        [&](float w) {
            BeginPanel(Tr(AIM_P_MAIN), w);
            Check(Tr(AIM_ENABLE), &a.on);
            ComboRow(Tr(AIM_MODE), &a.mode, modeItems, 2);
            ComboRow(Tr(AIM_BONE), &a.bone, boneItems, 4);
            ComboRow(Tr(AIM_PRIO), &a.priority, prioItems, 3);
            Check(Tr(AIM_STICKY), &a.sticky);
            Check(Tr(AIM_YAWONLY), &a.yawOnly);
            Check(Tr(AIM_WALL), &a.wallCheck);
            EndPanel();

            BeginPanel(Tr(AIM_P_STATUS), w);
            const int s = ImClamp(g_aim.status, 0, (int)AIMST_COUNT - 1);
            InfoRow(Tr(AIM_STATUS), Tr(statusTxt[s]), s == AIMST_LOCK ? kOK : (s == AIMST_LINK || s == AIMST_NOCTRL || s == AIMST_NOFIRE ? ImVec4(1.f, 0.45f, 0.45f, 1.f) : kStatus));
            if (a.on) {
                char b[64];
                InfoRow(Tr(AIM_TARGET), g_aim.targetName[0] ? g_aim.targetName : "-", kMuted);
                snprintf(b, sizeof(b), "%.1f deg", g_aim.err);          InfoRow(Tr(AIM_ERR), b, kMuted);
                snprintf(b, sizeof(b), "%.1f deg", g_aim.linkDelta);    InfoRow(Tr(AIM_LINKD), b, kMuted);
                snprintf(b, sizeof(b), "%lld", g_aim.writes);           InfoRow(Tr(AIM_WRITES), b, kMuted);
                if (a.mode == 1) {
                    InfoRow(Tr(AIM_FIRE), !EspFire::g_ok ? Tr(AIM_FIRE_NA) : (EspFire::g_firing ? Tr(AIM_FIRE_ON) : Tr(AIM_FIRE_OFF)),
                            !EspFire::g_ok ? ImVec4(1.f, 0.45f, 0.45f, 1.f) : (EspFire::g_firing ? kOK : kMuted));
                    if (EspFire::g_ok && EspFire::g_bullets >= 0) { snprintf(b, sizeof(b), "%d", EspFire::g_bullets); InfoRow(Tr(AIM_AMMO), b, kMuted); }
                }
            }
            EndPanel();
        },
        [&](float w) {
            BeginPanel(Tr(AIM_P_TUNE), w);
            SliderRow(Tr(AIM_FOV), &a.fov, 1.f, 30.f, "%.1f deg");
            SliderRow(Tr(AIM_SMOOTH), &a.smooth, 1.f, 30.f, "%.1f");
            SliderRow(Tr(AIM_SPEED), &a.maxSpeed, 90.f, 1440.f, "%.0f/s");
            SliderRow(Tr(AIM_MAXD), &a.maxDist, 20.f, 400.f, "%.0fm");
            if (a.wallCheck) SliderRow(Tr(AIM_WALLTOL), &a.visTol, 0.05f, 0.5f, "%.2fs");
            EndPanel();

            BeginPanel(Tr(AIM_P_DRAW), w);
            Check(Tr(AIM_DRAWFOV), &a.drawFov);
            Check(Tr(AIM_DRAWTGT), &a.drawTarget);
            EndPanel();

            BeginPanel(Tr(AIM_P_NOTE), w);
            NoteText(Tr(AIM_NOTE));
            EndPanel();
        });

    // auto-save when something changed (same pattern as PageEsp)
    static EspCfg last; static bool lastInit = false;
    if (!lastInit) { memcpy(&last, &e, sizeof(EspCfg)); lastInit = true; }
    if (memcmp(&last, &e, sizeof(EspCfg)) != 0) { memcpy(&last, &e, sizeof(EspCfg)); EspSave(e); }
}
// ===== end AimCore =====

inline void DrawEsp(float countY) {
    EspCfg& e = E();
    static EspFrame f;
    f.count = 0;
    static bool crashChecked = false;
    if (!crashChecked) {                                              // รอบก่อนแครชระหว่างอ่านเกม? -> ปิดการอ่านเกมรอบนี้ (เข้าเกมได้ แล้วค่อยดูรายงาน)
        crashChecked = true;
        EspCrumb::Init();
        if (EspCrumb::PrevCrashed()) {
            e.readGame = false;
            EspLog("previous run stopped at '%s' (#%d) -> game reading is OFF this session. Enable it in SETTINGS > DEBUG when ready", EspCrumb::prev, EspCrumb::prevIdx);
        }
        EspCrumb::Set("idle");
    }
    // ไม่มีฟังก์ชัน ESP ไหนเปิดเลย = ไม่แตะเกม (ไม่อ่านหน่วยความจำ)  /  เปิดแสดงดีบักบนจอ = อ่านเพื่อรายงาน
    const bool want = e.name || e.health || e.box || e.skeleton || e.weapon || e.distance || e.line || e.arrow || e.radar || e.count || e.chams || e.tpp || e.spin || e.wskin || e.aim.on;
    if (!e.wskin && EspChams::g_skN > 0) EspChams::RestoreSkin();   // ปิดสกิน -> คืน WeaponAvatarID เดิม
    if ((!e.tpp && EspChams::g_camOn) || (!e.spin && EspChams::g_spinOn)) EspChams::RestoreLocal();
    if (!e.chams && EspChams::g_nTr > 0) EspChams::Restore();      // ปิด chams -> คืนค่า outline เดิม
    bool ok = e.demo ? (EspDemo(f), true) : ((want || e.dbgScreen) && e.readGame ? EspFetch(f) : false);
    g_espActive = ok && f.count > 0;
    if (e.dbgScreen) EspDbgOverlay();
    AimFrame(f);                                                       // AIMBOT (ทำงานหลัง EspFetch ทุกเฟรม; ปุ่ม/วงกลม FOV วาดที่นี่ด้วย)
    if (!g_espActive) return;

    ImDrawList* dl = ImGui::GetBackgroundDrawList();
    ImGuiIO& io = ImGui::GetIO();
    const float th = U(e.thick);

    // เรียงใกล้ -> ไกล (ใกล้สุดได้ข้อความก่อน, วาดไกลก่อนให้ใกล้ทับ)
    int ord[ESP_MAX_ENTS], n = ImMin(f.count, (int)ESP_MAX_ENTS);
    for (int i = 0; i < n; i++) {
        int j = i;
        while (j > 0 && f.ents[ord[j - 1]].dist > f.ents[i].dist) { ord[j] = ord[j - 1]; j--; }
        ord[j] = i;
    }
    const int labelBudget = (int)(e.labelMax + 0.5f);
    int shown = 0;

    for (int rank = n - 1; rank >= 0; rank--) {
        EspEntity& en = f.ents[ord[rank]];
        if (en.isTeam || en.dist > e.maxDist) continue;
        if (!en.visible && !e.behindWall) continue;
        shown++;

        float fade = e.fade ? 1.f - 0.6f * ImClamp((en.dist - 40.f) / ImMax(e.maxDist - 40.f, 1.f), 0.f, 1.f) : 1.f;
        float a = e.opacity * fade * (en.visible ? 1.f : e.hiddenDim);
        const bool vc = e.visColor && en.visKnown;       // visibility measured -> green / red instead of the palette colour
        auto CV = [&](float al) { return vc ? EspVisCol(en.visible, al) : EspCol(e.color, al); };
        ImU32 col = CV(a);

        if (!en.onScreen) { if (e.arrow) EArrow(dl, en, col); continue; }

        float bh = en.feet.y - en.head.y;
        if (bh < U(6.f)) continue;
        float bw = bh * 0.5f;
        ImVec2 p0(en.feet.x - bw * 0.5f, en.head.y), p1(en.feet.x + bw * 0.5f, en.feet.y);

        if (e.line) {
            ImVec2 from(io.DisplaySize.x * 0.5f, e.linePos == 0 ? 0.f : (e.linePos == 1 ? io.DisplaySize.y * 0.5f : io.DisplaySize.y));
            ELine(dl, from, ImVec2(en.feet.x, p1.y), CV(a * 0.45f), th * 0.7f);
        }
        if (e.skeleton) {
            if (!en.hasBones) EspBonesFromBox(en);
            ESkeleton(dl, en, CV(a * e.skelAlpha), th);
        }
        if (e.box)    EBox(dl, p0, p1, col, th, e.boxStyle, e.cornerLen);
        if (e.health) EHealth(dl, p0, p1, en.hp / ImMax(en.maxHp, 1.f), a, e.healthSide);

        if (rank < labelBudget && bh >= U(34.f)) {     // บน = ชื่อ / ล่าง = อาวุธ - ระยะ
            ImU32 tc = vc ? CV(a) : IM_COL32(245, 245, 255, (int)(255 * a));
            if (e.name) ELabel(dl, ImVec2(en.feet.x, p0.y - U(3.f)), en.name, tc, a, true);
            char buf[48]; buf[0] = 0;
            const bool hasW = e.weapon && en.weapon[0];
            if (hasW && e.distance)      snprintf(buf, sizeof(buf), "%s  -  %.0fm", en.weapon, en.dist);
            else if (hasW)               snprintf(buf, sizeof(buf), "%s", en.weapon);
            else if (e.distance)         snprintf(buf, sizeof(buf), "%.0fm", en.dist);
            ELabel(dl, ImVec2(en.feet.x, p1.y + U(3.f)), buf, vc ? CV(a) : IM_COL32(200, 200, 215, (int)(255 * a)), a, false);
        }
    }

    if (e.radar) ERadar(dl, f, e);
    if (e.count) {
        char buf[16]; snprintf(buf, sizeof(buf), "%d", shown);
        ELabel(dl, ImVec2(io.DisplaySize.x * 0.5f, countY), buf, EspCol(e.color, 1.f), 1.f, false);
    }
}
