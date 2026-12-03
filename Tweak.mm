// ============================================================
//  Tweak.mm  -  ONE-FILE ImGui (Metal) menu for iOS dylib
//  - Rounded purple UI (RADAR / TRIGGER & BHOP / HUD / SETTINGS)
//  - Top-center pill: [avatar] â¢ A â¢ B  + tap to open/close menu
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
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>
#include <time.h>
#include <string>
#include <vector>
#include <map>
#include <unordered_map>
#include "imgui.h"
#include "imgui_internal.h"
#include "imgui_impl_metal.h"

namespace ArssMenu {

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
    // remove ads (HadaliRemoteAds.AdNetworks)
    bool  removeAds = false;
    float menuAlpha = 1.0f;
    float uiScale = 0.75f;      // whole-UI scale (applied when the slider is released)
    float uiPending = 0.75f;
};
inline State& S() { static State s; return s; }
inline float g_safeTop = 0.f;
inline ImTextureID g_logo = (ImTextureID)0;   // KZ logo (loaded in ArssView init)


// ---------------- Remove Ads (IL2CPP, no hooking lib needed) ----------------
// Game: HadaliRemoteAds.AdNetworks (Singleton<AdNetworks>) -- from 12_full_scan.json
//   0x40  removeAdsPurchased   0x11C showAllAds   0x128 showAppOpenAds
//   0x138 showBannerSimpleAds  0x148 showBannerRectAds   RemoveAdPurchased() RVA 0x1E9C8B8
// Field offsets are resolved by NAME through the il2cpp API; the dump values are fallbacks.
namespace AdKill {
typedef void*  (*fn_domain_get)(void);
typedef void** (*fn_domain_get_assemblies)(void*, size_t*);
typedef void*  (*fn_assembly_get_image)(void*);
typedef void*  (*fn_class_from_name)(void*, const char*, const char*);
typedef void*  (*fn_class_get_parent)(void*);
typedef void*  (*fn_class_get_field)(void*, const char*);
typedef size_t (*fn_field_get_offset)(void*);
typedef void   (*fn_field_static_get_value)(void*, void*);
typedef void*  (*fn_class_get_method)(void*, const char*, int);
typedef uint32_t (*fn_method_param_count)(void*);
typedef void*  (*fn_runtime_invoke)(void*, void*, void**, void**);

struct Api {
    fn_domain_get domain_get; fn_domain_get_assemblies get_asms; fn_assembly_get_image asm_image;
    fn_class_from_name cls_from_name; fn_class_get_parent cls_parent; fn_class_get_field cls_field;
    fn_field_get_offset fld_off; fn_field_static_get_value fld_static; fn_class_get_method cls_method;
    fn_method_param_count m_params; fn_runtime_invoke invoke;
    void* klass = nullptr; void* instField = nullptr; void* removeMethod = nullptr;
    size_t oPurchased = 0x40, oAll = 0x11C, oOpen = 0x128, oBanS = 0x138, oBanR = 0x148;
    bool ready = false; bool tried = false;
};
inline Api& A() { static Api a; return a; }
inline int g_status = 0;        // 0 = off/idle, 1 = il2cpp not found, 2 = waiting for game, 3 = active
inline bool g_invoked = false;
inline double g_next = 0.0;

inline size_t Off(Api& a, const char* name, size_t fallback) {
    void* f = a.cls_field(a.klass, name);
    return f ? a.fld_off(f) : fallback;
}

inline bool Resolve() {
    Api& a = A();
    if (a.ready) return true;
    if (a.tried) return false;
    a.tried = true;
#define L(n) (void*)dlsym(RTLD_DEFAULT, n)
    a.domain_get = (fn_domain_get)L("il2cpp_domain_get");
    a.get_asms   = (fn_domain_get_assemblies)L("il2cpp_domain_get_assemblies");
    a.asm_image  = (fn_assembly_get_image)L("il2cpp_assembly_get_image");
    a.cls_from_name = (fn_class_from_name)L("il2cpp_class_from_name");
    a.cls_parent = (fn_class_get_parent)L("il2cpp_class_get_parent");
    a.cls_field  = (fn_class_get_field)L("il2cpp_class_get_field_from_name");
    a.fld_off    = (fn_field_get_offset)L("il2cpp_field_get_offset");
    a.fld_static = (fn_field_static_get_value)L("il2cpp_field_static_get_value");
    a.cls_method = (fn_class_get_method)L("il2cpp_class_get_method_from_name");
    a.m_params   = (fn_method_param_count)L("il2cpp_method_get_param_count");
    a.invoke     = (fn_runtime_invoke)L("il2cpp_runtime_invoke");
#undef L
    if (!a.domain_get || !a.get_asms || !a.asm_image || !a.cls_from_name || !a.cls_parent ||
        !a.cls_field || !a.fld_off || !a.fld_static) return false;

    void* dom = a.domain_get();
    if (!dom) { a.tried = false; return false; }
    size_t n = 0;
    void** asms = a.get_asms(dom, &n);
    for (size_t i = 0; asms && i < n && !a.klass; i++) {
        void* img = a.asm_image(asms[i]);
        if (img) a.klass = a.cls_from_name(img, "HadaliRemoteAds", "AdNetworks");
    }
    if (!a.klass) { a.tried = false; return false; }      // game not loaded yet -> retry later

    void* parent = a.cls_parent(a.klass);                 // Singleton<AdNetworks>
    a.instField = parent ? a.cls_field(parent, "instance") : nullptr;
    if (!a.instField) return false;

    a.oPurchased = Off(a, "removeAdsPurchased", a.oPurchased);
    a.oAll  = Off(a, "showAllAds", a.oAll);
    a.oOpen = Off(a, "showAppOpenAds", a.oOpen);
    a.oBanS = Off(a, "showBannerSimpleAds", a.oBanS);
    a.oBanR = Off(a, "showBannerRectAds", a.oBanR);
    if (a.cls_method) a.removeMethod = a.cls_method(a.klass, "RemoveAdPurchased", -1);
    a.ready = true;
    return true;
}

// call every frame from Draw(); does real work ~2x per second
inline void Tick(bool enabled) {
    if (!enabled) { g_status = 0; g_invoked = false; return; }
    double now = ImGui::GetTime();
    if (now < g_next) return;
    g_next = now + 0.5;

    if (!Resolve()) { g_status = A().tried ? 2 : 1; return; }
    Api& a = A();
    void* inst = nullptr;
    a.fld_static(a.instField, &inst);
    if (!inst) { g_status = 2; return; }

    uint8_t* p = (uint8_t*)inst;
    // the game's own "ads removed" state + switch every ad type off (remote config may flip them back, so we re-apply)
    p[a.oPurchased] = 1;
    p[a.oAll]  = 0;
    p[a.oOpen] = 0;
    p[a.oBanS] = 0;
    p[a.oBanR] = 0;

    // once: run the game's own RemoveAdPurchased() so banners already on screen get cleaned up
    if (!g_invoked) {
        g_invoked = true;
        if (a.removeMethod && a.invoke && a.m_params && a.m_params(a.removeMethod) == 0) {
            void* exc = nullptr;
            a.invoke(a.removeMethod, inst, nullptr, &exc);
        }
    }
    g_status = 3;
}
inline const char* StatusText() {
    switch (g_status) {
        case 1: return "il2cpp API not found";
        case 2: return "Waiting for game...";
        case 3: return "Active - ads disabled";
        default: return "Off";
    }
}
} // namespace AdKill

// ---------------- Game toolkit (IL2CPP, no hooking lib) ----------------
// Offline Unity FPS ("FPS Constructor" style): FPSPlayer / WeaponBehavior / AI / spawner ...
// Offsets come from 12_full_scan.json (OffsetDumper) but are re-resolved by NAME at runtime;
// the dump values are only fallbacks. Values we change are restored when a toggle is switched off.
namespace Game {
typedef void*    (*fn_domain_get)(void);
typedef void**   (*fn_get_asms)(void*, size_t*);
typedef void*    (*fn_asm_image)(void*);
typedef void*    (*fn_cls_from_name)(void*, const char*, const char*);
typedef void*    (*fn_cls_field)(void*, const char*);
typedef size_t   (*fn_fld_off)(void*);
typedef void     (*fn_fld_static)(void*, void*);
typedef void*    (*fn_cls_method)(void*, const char*, int);
typedef uint32_t (*fn_m_params)(void*);
typedef void*    (*fn_invoke)(void*, void*, void**, void**);
typedef void*    (*fn_resolve_icall)(const char*);
struct V3 { float x, y, z; };

enum Toggle {
    T_GOD, T_INFHP, T_REGEN, T_HPBOOST, T_SPEED, T_JUMP, T_STAMINA, T_NOFALL, T_MOVES,
    T_AMMO, T_NORECOIL, T_NOSPREAD, T_NOSWAY, T_RAPID, T_AUTO, T_DMG, T_FASTRELOAD, T_RANGE, T_SILENT,
    T_E_ONEHIT, T_E_PACIFY, T_E_SLOW, T_E_SCALE,
    T_SPIN, T_WOBBLE, T_GAMESPEED, T_GRAV,
    T_PACKS, T_PILL,
    T_ESP, T_RADAR, T_AIM, T_SILENT_AIM, T_AURA, T_TP, T_FOV, T_COUNT
};
enum Action { A_HEAL, A_KILLALL, A_WIN, A_UNLOCK, A_FREEPRICE, A_COINS, A_COUNT };

struct Cfg {
    bool  t[T_COUNT] = {};
    bool  act[A_COUNT] = {};
    float maxHp = 500.f, regenRate = 25.f;
    float speedMul = 2.f, jumpMul = 2.f;
    float rapidMul = 3.f, dmgMul = 5.f;
    float enemySpeed = 0.3f, enemyScale = 0.4f;
    float spinDps = 720.f;  bool spinReverse = false;
    float wobbleAmp = 12.f, wobbleFreq = 0.8f;
    float gameSpeed = 1.f,  gravY = -9.81f;
    // ESP / radar
    bool  espBox = true, espLine = false, espHp = true, espDist = true, espName = true, espItems = false;
    float espMaxDist = 150.f;
    float espCol[3]  = {1.00f, 0.25f, 0.30f};
    float itemCol[3] = {0.30f, 0.95f, 0.55f};
    float aimCol[3]  = {0.55f, 0.40f, 1.00f};
    float radarSize = 120.f, radarRange = 40.f;
    // aimbot / silent aim / aura
    int   aimMode = 0, aimBone = 0;               // mode: 0 always, 1 while firing, 2 while aiming (ADS)
    float aimFov = 14.f, aimSmooth = 8.f, aimMaxDist = 120.f, aimYOff = 0.f;
    bool  aimDraw = true, aimLine = true, invertPitch = false;
    float silentFov = 25.f, silentChance = 100.f;
    float auraRadius = 8.f, auraDps = 200.f;
    // camera
    float tpDist = 4.f, tpSide = 0.f, tpHeight = 0.f;
    float fovVal = 90.f;
};
inline Cfg& C() { static Cfg c; return c; }
inline bool NeedFast() { auto& t = C().t; return t[T_ESP] || t[T_RADAR] || t[T_AIM] || t[T_SILENT_AIM] || t[T_AURA]; }
inline int g_status = 0;   // 0 idle, 1 il2cpp api missing, 2 waiting for game, 3 ready/no player, 4 ready/player

//  X(member, namespace, class, field, fallbackOffset)
#define GAME_OFFSETS(X) \
 X(ui_player,  "", "GamePlayUIControllerModified", "_FPSPlayer",          0x88)  \
 X(pl_hp,      "", "FPSPlayer", "hitPoints",                0xD8)  \
 X(pl_maxhp,   "", "FPSPlayer", "maximumHitPoints",         0xDC)  \
 X(pl_inv,     "", "FPSPlayer", "invulnerable",             0x13C) \
 X(pl_regen,   "", "FPSPlayer", "regenerateHealth",         0x13D) \
 X(pl_maxreg,  "", "FPSPlayer", "maxRegenHealth",           0x140) \
 X(pl_regdel,  "", "FPSPlayer", "healthRegenDelay",         0x144) \
 X(pl_regrate, "", "FPSPlayer", "healthRegenRate",          0x148) \
 X(pl_walker,  "", "FPSPlayer", "FPSWalkerComponent",       0x38)  \
 X(pl_weapons, "", "FPSPlayer", "PlayerWeaponsComponent",   0x40)  \
 X(pl_look,    "", "FPSPlayer", "MouseLookComponent",       0x58)  \
 X(wk_walk,    "", "FPSRigidBodyWalker", "walkSpeed",           0xD4)  \
 X(wk_sprint,  "", "FPSRigidBodyWalker", "sprintSpeed",         0xD8)  \
 X(wk_jump,    "", "FPSRigidBodyWalker", "jumpSpeed",           0xE0)  \
 X(wk_asprint, "", "FPSRigidBodyWalker", "allowSprinting",      0x124) \
 X(wk_limspr,  "", "FPSRigidBodyWalker", "limitedSprint",       0x130) \
 X(wk_prone,   "", "FPSRigidBodyWalker", "allowProne",          0x149) \
 X(wk_ajump,   "", "FPSRigidBodyWalker", "allowJumping",        0x14A) \
 X(wk_crouch,  "", "FPSRigidBodyWalker", "allowCrouch",         0x14B) \
 X(wk_lean,    "", "FPSRigidBodyWalker", "allowLeaning",        0x14C) \
 X(wk_stamdep, "", "FPSRigidBodyWalker", "staminaDepleted",     0x145) \
 X(wk_fall,    "", "FPSRigidBodyWalker", "fallDamageMultiplier",0x288) \
 X(ml_miny,    "", "SmoothMouseLook", "minimumY",   0x48) \
 X(ml_maxy,    "", "SmoothMouseLook", "maximumY",   0x4C) \
 X(ml_rx,      "", "SmoothMouseLook", "rotationX",  0x50) \
 X(ml_ry,      "", "SmoothMouseLook", "rotationY",  0x54) \
 X(ml_recx,    "", "SmoothMouseLook", "recoilX",    0xA0) \
 X(ml_recy,    "", "SmoothMouseLook", "recoilY",    0xA4) \
 X(pw_beh,     "", "PlayerWeapons", "weaponBehaviors",                 0xA0) \
 X(pw_cur,     "", "PlayerWeapons", "CurrentWeaponBehaviorComponent",  0x48) \
 X(wb_ammo,    "", "WeaponBehavior", "ammo",                0x150) \
 X(wb_left,    "", "WeaponBehavior", "bulletsLeft",         0x154) \
 X(wb_clip,    "", "WeaponBehavior", "bulletsPerClip",      0x158) \
 X(wb_max,     "", "WeaponBehavior", "maxAmmo",             0x160) \
 X(wb_dmg,     "", "WeaponBehavior", "damage",              0x164) \
 X(wb_dmgamt,  "", "WeaponBehavior", "damageAmt",           0x168) \
 X(wb_range,   "", "WeaponBehavior", "range",               0x170) \
 X(wb_rangeamt,"", "WeaponBehavior", "rangeAmt",            0x174) \
 X(wb_rate,    "", "WeaponBehavior", "fireRate",            0x178) \
 X(wb_semi,    "", "WeaponBehavior", "semiAuto",            0x206) \
 X(wb_burst,   "", "WeaponBehavior", "burstFire",           0x208) \
 X(wb_silent,  "", "WeaponBehavior", "silentShots",         0x219) \
 X(wb_swz,     "", "WeaponBehavior", "swayAmountUnzoomed",  0x358) \
 X(wb_swzm,    "", "WeaponBehavior", "swayAmountZoomed",    0x35C) \
 X(wb_swi,     "", "WeaponBehavior", "idleSwayAmt",         0x360) \
 X(wb_swiz,    "", "WeaponBehavior", "zoomIdleSwayAmt",     0x368) \
 X(wb_reload,  "", "WeaponBehavior", "reloadTime",          0x3E4) \
 X(wb_spread,  "", "WeaponBehavior", "shotSpread",          0x5C8) \
 X(wb_spramt,  "", "WeaponBehavior", "shotSpreadAmt",       0x5CC) \
 X(wb_ku,      "", "WeaponBehavior", "kickUp",              0x5E0) \
 X(wb_ks,      "", "WeaponBehavior", "kickSide",            0x5E4) \
 X(wb_kr,      "", "WeaponBehavior", "kickRoll",            0x5E8) \
 X(wb_kuamt,   "", "WeaponBehavior", "kickUpAmt",           0x5F0) \
 X(wb_ksamt,   "", "WeaponBehavior", "kickSideAmt",         0x5F4) \
 X(wb_kramt,   "", "WeaponBehavior", "kickRollAmt",         0x5F8) \
 X(wb_kbu,     "", "WeaponBehavior", "kickBackAmtUnzoom",   0x5FC) \
 X(wb_kbz,     "", "WeaponBehavior", "kickBackAmtZoom",     0x600) \
 X(ds_score,   "", "Data_Store", "score",             0x20) \
 X(ds_total,   "", "Data_Store", "totalScore",        0x24) \
 X(ds_packs,   "", "Data_Store", "TotalHealthPackets",0x2C) \
 X(ds_gren,    "", "Data_Store", "TotalGernade",      0x30) \
 X(ds_spins,   "", "Data_Store", "TotalSpinTurns",    0x34) \
 X(ec_total,   "", "EnemyCounter", "TotalEnemies",    0x20) \
 X(ec_left,    "", "EnemyCounter", "EnemiesLeft",     0x30) \
 X(ws_all,     "", "Weapopons_Statics", "AllWeapons",      0x20) \
 X(ws_unl,     "", "Weapopons_Statics", "unlockedweapons", 0x34) \
 X(wp_price,   "", "Weapon", "price",  0x10) \
 X(wp_locked,  "", "Weapon", "Locked", 0x14) \
 X(sp_active,  "", "spawner", "activeSpawnedEnemies", 0x128) \
 X(ai_cd,      "", "AI", "CharacterDamageComponent", 0x80)  \
 X(ai_run,     "", "AI", "runSpeed",        0xEC)  \
 X(ai_walk,    "", "AI", "walkSpeed",       0xF0)  \
 X(ai_shoot,   "", "AI", "shootRange",      0x24C) \
 X(ai_attack,  "", "AI", "attackRange",     0x250) \
 X(ai_listen,  "", "AI", "listenRange",     0x254) \
 X(ai_attamt,  "", "AI", "attackRangeAmt",  0x260) \
 X(cd_hp,      "", "CharacterDamage", "hitPoints",   0x4C) \
 X(cd_tr,      "", "CharacterDamage", "myTransform", 0xE0) \
 X(ai_tr,      "", "AI", "myTransform",     0x120) \
 X(ai_eye,     "", "AI", "eyeHeight",       0x274) \
 X(cd_inithp,  "", "CharacterDamage", "initialHitPoints", 0x50) \
 X(wb_lastfire,"", "WeaponBehavior", "lastFireTime",      0x710) \
 X(wb_proj,    "", "WeaponBehavior", "projectileCount",   0x17C) \
 X(wb_shoot,   "", "WeaponBehavior", "shooting",          0x3CD) \
 X(pl_camctl,  "", "FPSPlayer", "CameraControlComponent", 0x70)  \
 X(pl_zoomed,  "", "FPSPlayer", "zoomed",                 0x1B8) \
 X(cc_allowtp, "", "CameraControl", "allowThirdPerson",   0x104) \
 X(cc_tpact,   "", "CameraControl", "thirdPersonActive",  0x106) \
 X(cc_offset,  "", "CameraControl", "offset",             0x174) \
 X(cc_minzoom, "", "CameraControl", "minZoom",            0x184) \
 X(cc_maxzoom, "", "CameraControl", "maxZoom",            0x188) \
 X(cc_zoomdist,"", "CameraControl", "zoomDistance",       0x1A8) \
 X(cc_pc,      "", "CameraControl", "PlayerCharacterComponent", 0xA8) \
 X(pc_vis,     "", "PlayerCharacter", "displayVisibleBody", 0xD8) \
 X(ml_tp,      "", "SmoothMouseLook", "thirdPerson",      0xAA)

struct Offs {
#define X(n, ns, cls, fld, fb) size_t n = fb;
    GAME_OFFSETS(X)
#undef X
};

struct Rt {
    fn_domain_get domain_get = nullptr;  fn_get_asms get_asms = nullptr;  fn_asm_image asm_image = nullptr;
    fn_cls_from_name cls_from_name = nullptr;  fn_cls_field cls_field = nullptr;  fn_fld_off fld_off = nullptr;
    fn_fld_static fld_static = nullptr;  fn_cls_method cls_method = nullptr;  fn_m_params m_params = nullptr;
    fn_invoke invoke = nullptr;  fn_resolve_icall resolve_icall = nullptr;
    void* (*unbox)(void*) = nullptr;  void* (*cls_type)(void*) = nullptr;  void* (*type_obj)(void*) = nullptr;
    // Unity managed methods (resolved by name; work on every Unity version)
    void *mCamMain = nullptr, *mW2S = nullptr, *mSetFov = nullptr, *mGetFov = nullptr, *mPixW = nullptr, *mPixH = nullptr;
    void *mGetPos = nullptr, *mFwd = nullptr, *mCompTr = nullptr, *mFindObjs = nullptr;
    bool findSort = false;
    std::vector<void*> images;
    std::map<std::string, void*> klass;
    Offs o;
    bool ready = false, apiMissing = false;
    void* dieM = nullptr;
    // Unity icalls (resolved by name, several spellings for different Unity versions)
    void (*setTimeScale)(float) = nullptr;
    void (*setGravInj)(V3*) = nullptr;   void (*setGravVal)(V3) = nullptr;
    void (*getGravInj)(V3*) = nullptr;   V3 (*getGravVal)(void) = nullptr;
    void (*setScaleInj)(void*, V3*) = nullptr;  void (*setScaleVal)(void*, V3) = nullptr;
    void (*getScaleInj)(void*, V3*) = nullptr;  V3 (*getScaleVal)(void*) = nullptr;
};
inline Rt& R() { static Rt r; return r; }

inline double NowSec() { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return ts.tv_sec + ts.tv_nsec * 1e-9; }
inline bool Valid(const void* p) { uintptr_t u = (uintptr_t)p; return u > 0x100000000ULL && !(u & 7); }
template <class T> inline T Rd(const void* o, size_t off) { T v; memcpy(&v, (const char*)o + off, sizeof(T)); return v; }
template <class T> inline void Wr(void* o, size_t off, T v) { memcpy((char*)o + off, &v, sizeof(T)); }
inline void* Ptr(const void* o, size_t off) { if (!Valid(o)) return nullptr; void* p = Rd<void*>(o, off); return Valid(p) ? p : nullptr; }
template <class T> inline void Set(void* o, size_t off, T v) { if (Valid(o)) Wr<T>(o, off, v); }

// remember the game's own value of a field before we change it, restore when the toggle goes off
inline std::unordered_map<uintptr_t, uint32_t>& Orig() { static std::unordered_map<uintptr_t, uint32_t> m; return m; }
template <class T> inline void Patch(void* o, size_t off, bool on, T val) {
    if (!Valid(o)) return;
    auto& m = Orig(); uintptr_t k = (uintptr_t)o + off; auto it = m.find(k);
    if (on) {
        if (it == m.end()) { uint32_t b = 0; memcpy(&b, (char*)o + off, sizeof(T)); m[k] = b; }
        Wr<T>(o, off, val);
    } else if (it != m.end()) {
        T v; memcpy(&v, &it->second, sizeof(T)); Wr<T>(o, off, v); m.erase(it);
    }
}
template <class T> inline void PatchMul(void* o, size_t off, bool on, float mul) {
    if (!Valid(o)) return;
    auto& m = Orig(); uintptr_t k = (uintptr_t)o + off; auto it = m.find(k);
    if (on) {
        T base;
        if (it == m.end()) { base = Rd<T>(o, off); uint32_t b = 0; memcpy(&b, &base, sizeof(T)); m[k] = b; }
        else memcpy(&base, &it->second, sizeof(T));
        Wr<T>(o, off, (T)((float)base * mul));
    } else if (it != m.end()) {
        T v; memcpy(&v, &it->second, sizeof(T)); Wr<T>(o, off, v); m.erase(it);
    }
}

inline void* Klass(const char* ns, const char* name) {
    Rt& r = R(); std::string key = std::string(ns) + "." + name;
    auto it = r.klass.find(key); if (it != r.klass.end()) return it->second;
    void* k = nullptr;
    for (void* img : r.images) { k = r.cls_from_name(img, ns, name); if (k) break; }
    if (k) r.klass[key] = k;
    return k;
}
inline size_t FieldOff(const char* ns, const char* cls, const char* fld, size_t fb) {
    void* k = Klass(ns, cls); if (!k) return fb;
    void* f = R().cls_field(k, fld);
    return f ? R().fld_off(f) : fb;
}
struct SRef { const char* cls; const char* fld; void* f; };
inline SRef s_ui  {"GamePlayUIControllerModified", "share",     nullptr};
inline SRef s_ds  {"Data_Store",                   "Instance",  nullptr};
inline SRef s_ec  {"EnemyCounter",                 "_instance", nullptr};
inline SRef s_ws  {"Weapopons_Statics",            "share",     nullptr};
inline SRef s_sp  {"spawner",                      "_instance", nullptr};
inline void* SGet(SRef& s) {
    Rt& r = R();
    if (!s.f) { void* k = Klass("", s.cls); if (!k) return nullptr; s.f = r.cls_field(k, s.fld); if (!s.f) return nullptr; }
    void* v = nullptr; r.fld_static(s.f, &v);
    return Valid(v) ? v : nullptr;
}

inline bool Resolve(double now) {
    Rt& r = R();
    if (r.ready) return true;
    if (r.apiMissing) return false;
    static double nextTry = 0; if (now < nextTry) return false; nextTry = now + 1.0;
#define L(n) (void*)dlsym(RTLD_DEFAULT, n)
    r.domain_get = (fn_domain_get)L("il2cpp_domain_get");
    r.get_asms = (fn_get_asms)L("il2cpp_domain_get_assemblies");
    r.asm_image = (fn_asm_image)L("il2cpp_assembly_get_image");
    r.cls_from_name = (fn_cls_from_name)L("il2cpp_class_from_name");
    r.cls_field = (fn_cls_field)L("il2cpp_class_get_field_from_name");
    r.fld_off = (fn_fld_off)L("il2cpp_field_get_offset");
    r.fld_static = (fn_fld_static)L("il2cpp_field_static_get_value");
    r.cls_method = (fn_cls_method)L("il2cpp_class_get_method_from_name");
    r.m_params = (fn_m_params)L("il2cpp_method_get_param_count");
    r.invoke = (fn_invoke)L("il2cpp_runtime_invoke");
    r.resolve_icall = (fn_resolve_icall)L("il2cpp_resolve_icall");
    r.unbox    = (void* (*)(void*))L("il2cpp_object_unbox");
    r.cls_type = (void* (*)(void*))L("il2cpp_class_get_type");
    r.type_obj = (void* (*)(void*))L("il2cpp_type_get_object");
#undef L
    if (!r.domain_get || !r.get_asms || !r.asm_image || !r.cls_from_name || !r.cls_field || !r.fld_off || !r.fld_static) {
        r.apiMissing = true; g_status = 1; return false;
    }
    void* dom = r.domain_get(); if (!dom) { g_status = 2; return false; }
    size_t n = 0; void** asms = r.get_asms(dom, &n);
    r.images.clear();
    for (size_t i = 0; asms && i < n; i++) { void* img = r.asm_image(asms[i]); if (img) r.images.push_back(img); }
    r.klass.clear();
    if (!Klass("", "FPSPlayer") || !Klass("", "WeaponBehavior")) { g_status = 2; return false; }   // game not loaded yet

#define X(m, ns, cls, fld, fb) r.o.m = FieldOff(ns, cls, fld, fb);
    GAME_OFFSETS(X)
#undef X
    if (r.cls_method) { void* k = Klass("", "CharacterDamage"); if (k) r.dieM = r.cls_method(k, "Die", -1); }
    if (r.cls_method) {
        auto M = [&](void* k, const char* n, int pc) -> void* { return k ? r.cls_method(k, n, pc) : nullptr; };
        void* kc = Klass("UnityEngine", "Camera");
        void* kt = Klass("UnityEngine", "Transform");
        void* kp = Klass("UnityEngine", "Component");
        void* ko = Klass("UnityEngine", "Object");
        r.mCamMain = M(kc, "get_main", 0);            r.mW2S    = M(kc, "WorldToScreenPoint", 1);
        r.mSetFov  = M(kc, "set_fieldOfView", 1);     r.mGetFov = M(kc, "get_fieldOfView", 0);
        r.mPixW    = M(kc, "get_pixelWidth", 0);      r.mPixH   = M(kc, "get_pixelHeight", 0);
        r.mGetPos  = M(kt, "get_position", 0);        r.mFwd    = M(kt, "get_forward", 0);
        r.mCompTr  = M(kp, "get_transform", 0);
        r.mFindObjs = M(ko, "FindObjectsOfType", 1);
        if (!r.mFindObjs) { r.mFindObjs = M(ko, "FindObjectsByType", 2); r.findSort = r.mFindObjs != nullptr; }
    }
    if (r.resolve_icall) {
        auto I = [&](const char* a) { return r.resolve_icall(a); };
        r.setTimeScale = (void (*)(float))I("UnityEngine.Time::set_timeScale(System.Single)");
        if ((r.setGravInj = (void (*)(V3*))I("UnityEngine.Physics::set_gravity_Injected(UnityEngine.Vector3&)"))) {
            r.getGravInj = (void (*)(V3*))I("UnityEngine.Physics::get_gravity_Injected(UnityEngine.Vector3&)");
        } else {
            r.setGravVal = (void (*)(V3))I("UnityEngine.Physics::set_gravity(UnityEngine.Vector3)");
            r.getGravVal = (V3 (*)(void))I("UnityEngine.Physics::get_gravity()");
        }
        if ((r.setScaleInj = (void (*)(void*, V3*))I("UnityEngine.Transform::set_localScale_Injected(UnityEngine.Vector3&)"))) {
            r.getScaleInj = (void (*)(void*, V3*))I("UnityEngine.Transform::get_localScale_Injected(UnityEngine.Vector3&)");
        } else {
            r.setScaleVal = (void (*)(void*, V3))I("UnityEngine.Transform::set_localScale(UnityEngine.Vector3)");
            r.getScaleVal = (V3 (*)(void*))I("UnityEngine.Transform::get_localScale()");
        }
    }
    r.ready = true;
    return true;
}

inline bool GetScale(void* tr, V3& out) {
    Rt& r = R();
    if (r.getScaleInj) { r.getScaleInj(tr, &out); return true; }
    if (r.getScaleVal) { out = r.getScaleVal(tr); return true; }
    return false;
}
inline void SetScale(void* tr, V3 v) {
    Rt& r = R();
    if (r.setScaleInj) r.setScaleInj(tr, &v); else if (r.setScaleVal) r.setScaleVal(tr, v);
}
inline bool CanScale() { Rt& r = R(); return (r.setScaleInj && r.getScaleInj) || (r.setScaleVal && r.getScaleVal); }

// ---------------- Unity API through managed methods ----------------
inline V3 operator-(V3 a, V3 b) { return V3{a.x - b.x, a.y - b.y, a.z - b.z}; }
inline float Dot3(V3 a, V3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
inline float Len3(V3 a) { return sqrtf(Dot3(a, a)); }
inline float Clampf(float v, float a, float b) { return v < a ? a : (v > b ? b : v); }
inline float WrapDeg(float a) { a = fmodf(a, 360.f); if (a > 180.f) a -= 360.f; if (a < -180.f) a += 360.f; return a; }

inline void* Inv(void* m, void* self, void** args) {
    Rt& r = R(); if (!m || !r.invoke) return nullptr;
    void* exc = nullptr; void* ret = r.invoke(m, self, args, &exc);
    return exc ? nullptr : ret;
}
inline bool Unbox(void* b, void* out, size_t n) {
    Rt& r = R(); if (!b || !r.unbox) return false;
    void* p = r.unbox(b); if (!p) return false;
    memcpy(out, p, n); return true;
}
inline void* MainCam()            { return Inv(R().mCamMain, nullptr, nullptr); }
inline void* CompTr(void* comp)   { return Valid(comp) ? Inv(R().mCompTr, comp, nullptr) : nullptr; }
inline bool  TrPos(void* tr, V3& o) { return Valid(tr) && Unbox(Inv(R().mGetPos, tr, nullptr), &o, sizeof(V3)); }
inline bool  TrFwd(void* tr, V3& o) { return Valid(tr) && Unbox(Inv(R().mFwd, tr, nullptr), &o, sizeof(V3)); }
inline bool  W2S(void* cam, V3 w, V3& o) { void* a[1] = { &w }; return Valid(cam) && Unbox(Inv(R().mW2S, cam, a), &o, sizeof(V3)); }
inline bool  CamInt(void* m, void* cam, int& o)     { return Unbox(Inv(m, cam, nullptr), &o, sizeof(int)); }
inline bool  CamFloat(void* m, void* cam, float& o) { return Unbox(Inv(m, cam, nullptr), &o, sizeof(float)); }

// ---------------- per-frame snapshot: camera + live enemies ----------------
struct Tgt { void* ai; void* cd; V3 pos; float hp, maxhp, h; };
struct Frame {
    bool ok = false; void* cam = nullptr;
    V3 cpos{0, 0, 0}, fwd{0, 0, 1}; float fov = 60.f; int sw = 1, sh = 1;
    Tgt t[256]; int n = 0;
};
inline Frame& F() { static Frame f; return f; }

inline void BuildFrame(void** en, int ne, Offs& o) {
    Frame& f = F(); Rt& r = R();
    f.ok = false; f.n = 0;
    if (!r.mCamMain || !r.mGetPos || !r.mFwd || !r.mCompTr || !r.invoke || !r.unbox) return;
    void* cam = MainCam(); if (!Valid(cam)) return;
    void* ctr = CompTr(cam); if (!ctr) return;
    if (!TrPos(ctr, f.cpos) || !TrFwd(ctr, f.fwd)) return;
    f.cam = cam;
    float fv = 60.f; if (!CamFloat(r.mGetFov, cam, fv) || fv < 5.f || fv > 170.f) fv = 60.f; f.fov = fv;
    int w = 0, h = 0;
    if (!CamInt(r.mPixW, cam, w) || !CamInt(r.mPixH, cam, h) || w <= 0 || h <= 0) {
        ImGuiIO& io = ImGui::GetIO();
        w = (int)(io.DisplaySize.x * io.DisplayFramebufferScale.x); h = (int)(io.DisplaySize.y * io.DisplayFramebufferScale.y);
        if (w <= 0 || h <= 0) return;
    }
    f.sw = w; f.sh = h;
    for (int i = 0; i < ne && f.n < 256; i++) {
        void* ai = en[i]; void* cd = Ptr(ai, o.ai_cd); if (!cd) continue;
        float hp = Rd<float>(cd, o.cd_hp); if (!(hp > 0.f) || hp > 1e7f) continue;
        void* tr = Ptr(ai, o.ai_tr); if (!tr) tr = Ptr(cd, o.cd_tr);
        V3 p; if (!tr || !TrPos(tr, p)) continue;
        Tgt& t = f.t[f.n++]; t.ai = ai; t.cd = cd; t.pos = p; t.hp = hp;
        float mx = Rd<float>(cd, o.cd_inithp); t.maxhp = (mx >= hp && mx < 1e7f) ? mx : hp;
        float eh = Rd<float>(ai, o.ai_eye);    t.h = (eh > 0.5f && eh < 3.f) ? eh + 0.15f : 1.8f;
    }
    f.ok = true;
}

inline V3 Bone(const Tgt& t, int bone, float yoff) {
    float k = bone == 0 ? t.h - 0.12f : (bone == 1 ? t.h * 0.72f : t.h * 0.5f);
    return V3{t.pos.x, t.pos.y + k + yoff, t.pos.z};
}
inline const Tgt* PickTarget(const Frame& f, float fovDeg, float maxDist, int bone, float yoff, V3* outPt) {
    const Tgt* best = nullptr; float bestAng = fovDeg;
    for (int i = 0; i < f.n; i++) {
        V3 p = Bone(f.t[i], bone, yoff), d = p - f.cpos; float dist = Len3(d);
        if (dist < 0.5f || dist > maxDist) continue;
        float ang = acosf(Clampf(Dot3(f.fwd, d) / dist, -1.f, 1.f)) * 57.29578f;
        if (ang < bestAng) { bestAng = ang; best = &f.t[i]; if (outPt) *outPt = p; }
    }
    return best;
}
inline void HurtTarget(void* cd, float dmg) {
    Rt& r = R(); Offs& o = r.o;
    float hp = Rd<float>(cd, o.cd_hp) - dmg;
    if (hp > 0.f) { Set<float>(cd, o.cd_hp, hp); return; }
    Set<float>(cd, o.cd_hp, 0.f);
    if (r.dieM && r.invoke && r.m_params && r.m_params(r.dieM) == 0) { void* exc = nullptr; r.invoke(r.dieM, cd, nullptr, &exc); }
}

// ---------------- item list (health / ammo / weapon pickups), refreshed ~1x per second ----------------
struct Item { void* obj; int kind; };
inline std::vector<Item>& Items() { static std::vector<Item> v; return v; }
inline void RefreshItems() {
    Rt& r = R(); auto& v = Items(); v.clear();
    if (!r.mFindObjs || !r.type_obj || !r.cls_type) return;
    static const char* names[] = {"HealthPickup", "AmmoPickup", "WeaponPickup", "FoodPickup", "DrinkPickup"};
    for (int k = 0; k < 5; k++) {
        void* kl = Klass("", names[k]); if (!kl) continue;
        void* tobj = r.type_obj(r.cls_type(kl)); if (!tobj) continue;
        int sortMode = 0; void* a[2] = { tobj, &sortMode };
        void* arr = Inv(r.mFindObjs, nullptr, a); if (!Valid(arr)) continue;
        int n = Rd<int>(arr, 0x18); if (n < 0 || n > 128) continue;
        for (int i = 0; i < n && v.size() < 160; i++) { void* ob = Ptr(arr, 0x20 + 8 * i); if (ob) v.push_back(Item{ob, k}); }
    }
}

// ---------------- drawing (ImGui background draw list = under the menu, never blocks touches) ----------------
inline ImU32 Col3(const float* c, float a = 1.f) { return ImGui::GetColorU32(ImVec4(c[0], c[1], c[2], a)); }
inline void Label(ImDrawList* dl, ImVec2 p, ImU32 col, const char* s) {
    ImVec2 sz = ImGui::CalcTextSize(s); float fs = ImGui::GetFontSize() * 0.82f; sz.x *= 0.82f;
    p.x -= sz.x * 0.5f;
    dl->AddText(ImGui::GetFont(), fs, ImVec2(p.x + 1, p.y + 1), IM_COL32(0, 0, 0, 230), s);
    dl->AddText(ImGui::GetFont(), fs, p, col, s);
}

inline void DrawEsp(Cfg& c) {
    Frame& f = F(); if (!f.ok) return;
    ImGuiIO& io = ImGui::GetIO(); ImDrawList* dl = ImGui::GetBackgroundDrawList();
    float sx = io.DisplaySize.x / (float)f.sw, sy = io.DisplaySize.y / (float)f.sh;
    ImU32 colE = Col3(c.espCol), colB = IM_COL32(0, 0, 0, 200);
    for (int i = 0; i < f.n; i++) {
        const Tgt& t = f.t[i];
        float dist = Len3(t.pos - f.cpos); if (dist > c.espMaxDist) continue;
        V3 a, b, top = t.pos; top.y += t.h;
        if (!W2S(f.cam, t.pos, a) || a.z <= 0.f || !W2S(f.cam, top, b)) continue;
        ImVec2 pa(a.x * sx, (f.sh - a.y) * sy), pb(b.x * sx, (f.sh - b.y) * sy);
        float y0 = fminf(pa.y, pb.y), y1 = fmaxf(pa.y, pb.y), h = y1 - y0; if (h < 3.f) continue;
        float w = h * 0.5f, x0 = pa.x - w * 0.5f, x1 = pa.x + w * 0.5f;
        if (c.espLine) dl->AddLine(ImVec2(io.DisplaySize.x * 0.5f, io.DisplaySize.y), ImVec2(pa.x, y1), colE, 1.2f);
        if (c.espBox) {
            dl->AddRect(ImVec2(x0 - 1, y0 - 1), ImVec2(x1 + 1, y1 + 1), colB, 0.f, 0, 3.f);
            dl->AddRect(ImVec2(x0, y0), ImVec2(x1, y1), colE, 0.f, 0, 1.5f);
        }
        if (c.espHp) {
            float fr = Clampf(t.hp / t.maxhp, 0.f, 1.f);
            ImU32 hc = IM_COL32((int)(255 * (1.f - fr)), (int)(255 * fr), 40, 255);
            dl->AddRectFilled(ImVec2(x0 - 6, y0 - 1), ImVec2(x0 - 3, y1 + 1), IM_COL32(0, 0, 0, 180));
            dl->AddRectFilled(ImVec2(x0 - 5, y1 - h * fr), ImVec2(x0 - 4, y1), hc);
        }
        char buf[48]; buf[0] = 0;
        if (c.espName && c.espDist) snprintf(buf, sizeof(buf), "Enemy  %.0fm", dist);
        else if (c.espName)         snprintf(buf, sizeof(buf), "Enemy");
        else if (c.espDist)         snprintf(buf, sizeof(buf), "%.0fm", dist);
        if (buf[0]) Label(dl, ImVec2(pa.x, y0 - 14.f), IM_COL32(255, 255, 255, 255), buf);
    }
    if (c.espItems) {
        static const char* nm[] = {"Health", "Ammo", "Weapon", "Food", "Drink"};
        ImU32 colI = Col3(c.itemCol);
        for (const Item& it : Items()) {
            if (!Valid(it.obj) || !Rd<void*>(it.obj, 0x10)) continue;      // destroyed Unity object
            void* tr = CompTr(it.obj); V3 p, sp;
            if (!tr || !TrPos(tr, p)) continue;
            float d = Len3(p - f.cpos); if (d > c.espMaxDist) continue;
            if (!W2S(f.cam, p, sp) || sp.z <= 0.f) continue;
            ImVec2 q(sp.x * sx, (f.sh - sp.y) * sy);
            dl->AddCircleFilled(q, 3.5f, colI, 10);
            dl->AddCircle(q, 5.5f, IM_COL32(0, 0, 0, 200), 12, 1.2f);
            char buf[40]; snprintf(buf, sizeof(buf), "%s %.0fm", nm[it.kind], d);
            Label(dl, ImVec2(q.x, q.y + 7.f), colI, buf);
        }
    }
}

inline void DrawRadar(Cfg& c) {
    Frame& f = F(); if (!f.ok) return;
    ImDrawList* dl = ImGui::GetBackgroundDrawList();
    float rad = c.radarSize * 0.5f;
    ImVec2 cen(rad + 12.f, g_safeTop + 70.f + rad);
    dl->AddCircleFilled(cen, rad, IM_COL32(8, 8, 18, 170), 48);
    dl->AddCircle(cen, rad, IM_COL32(124, 77, 255, 200), 48, 1.5f);
    dl->AddLine(ImVec2(cen.x - rad, cen.y), ImVec2(cen.x + rad, cen.y), IM_COL32(255, 255, 255, 30));
    dl->AddLine(ImVec2(cen.x, cen.y - rad), ImVec2(cen.x, cen.y + rad), IM_COL32(255, 255, 255, 30));
    float fl = sqrtf(f.fwd.x * f.fwd.x + f.fwd.z * f.fwd.z); if (fl < 1e-4f) fl = 1.f;
    float fx = f.fwd.x / fl, fz = f.fwd.z / fl;          // forward on the ground plane
    float rx = fz, rz = -fx;                              // right on the ground plane
    ImU32 colE = Col3(c.espCol);
    for (int i = 0; i < f.n; i++) {
        V3 d = f.t[i].pos - f.cpos;
        float px = (d.x * rx + d.z * rz) / c.radarRange * rad;
        float py = (d.x * fx + d.z * fz) / c.radarRange * rad;
        float len = sqrtf(px * px + py * py);
        if (len > rad - 4.f) { float k = (rad - 4.f) / len; px *= k; py *= k; }
        dl->AddCircleFilled(ImVec2(cen.x + px, cen.y - py), 3.2f, colE, 10);
    }
    dl->AddTriangleFilled(ImVec2(cen.x, cen.y - 6), ImVec2(cen.x - 4.5f, cen.y + 4), ImVec2(cen.x + 4.5f, cen.y + 4), IM_COL32(255, 255, 255, 255));
}

// line from the crosshair to the enemy that is currently locked inside the FOV
inline void DrawLockLine(Cfg& c, V3 pt, bool hard) {
    Frame& f = F(); if (!f.ok) return;
    V3 sp; if (!W2S(f.cam, pt, sp) || sp.z <= 0.f) return;
    ImGuiIO& io = ImGui::GetIO(); ImDrawList* dl = ImGui::GetBackgroundDrawList();
    ImVec2 cen(io.DisplaySize.x * 0.5f, io.DisplaySize.y * 0.5f);
    ImVec2 q(sp.x * io.DisplaySize.x / (float)f.sw, (f.sh - sp.y) * io.DisplaySize.y / (float)f.sh);
    ImU32 col = hard ? IM_COL32(255, 70, 70, 255) : Col3(c.aimCol, 0.95f);
    dl->AddLine(cen, q, IM_COL32(0, 0, 0, 200), 3.5f);
    dl->AddLine(cen, q, col, 1.8f);
    dl->AddCircle(q, 8.f, IM_COL32(0, 0, 0, 200), 20, 3.f);
    dl->AddCircle(q, 8.f, col, 20, 1.6f);
    dl->AddCircleFilled(q, 2.2f, col, 8);
    Label(dl, ImVec2(q.x, q.y - 24.f), col, hard ? "LOCK" : "SILENT");
}

inline void DrawFovCircle(Cfg& c, float deg, float alpha) {
    Frame& f = F(); if (!f.ok) return;
    ImGuiIO& io = ImGui::GetIO();
    deg = Clampf(deg, 0.5f, 80.f);
    float half = tanf(f.fov * 0.5f * 0.0174533f);
    float rpx = tanf(deg * 0.0174533f) / half * (io.DisplaySize.y * 0.5f);
    ImGui::GetBackgroundDrawList()->AddCircle(ImVec2(io.DisplaySize.x * 0.5f, io.DisplaySize.y * 0.5f), rpx, Col3(c.aimCol, alpha), 64, 1.2f);
}

inline void ProcessWeapon(void* wb, Cfg& c, Offs& o) {
    if (!Valid(wb)) return;
    auto& t = c.t;
    if (t[T_AMMO]) {
        int clip = Rd<int>(wb, o.wb_clip), mx = Rd<int>(wb, o.wb_max);
        if (clip > 0 && clip < 100000) Set<int>(wb, o.wb_left, clip);
        if (mx > 0 && mx < 100000)     Set<int>(wb, o.wb_ammo, mx);
    }
    Patch<float>(wb, o.wb_ku,    t[T_NORECOIL], 0.f);  Patch<float>(wb, o.wb_ks,    t[T_NORECOIL], 0.f);
    Patch<float>(wb, o.wb_kr,    t[T_NORECOIL], 0.f);  Patch<float>(wb, o.wb_kuamt, t[T_NORECOIL], 0.f);
    Patch<float>(wb, o.wb_ksamt, t[T_NORECOIL], 0.f);  Patch<float>(wb, o.wb_kramt, t[T_NORECOIL], 0.f);
    Patch<float>(wb, o.wb_kbu,   t[T_NORECOIL], 0.f);  Patch<float>(wb, o.wb_kbz,   t[T_NORECOIL], 0.f);
    Patch<float>(wb, o.wb_spread,  t[T_NOSPREAD], 0.f); Patch<float>(wb, o.wb_spramt, t[T_NOSPREAD], 0.f);
    Patch<float>(wb, o.wb_swz, t[T_NOSWAY], 0.f);  Patch<float>(wb, o.wb_swzm, t[T_NOSWAY], 0.f);
    Patch<float>(wb, o.wb_swi, t[T_NOSWAY], 0.f);  Patch<float>(wb, o.wb_swiz, t[T_NOSWAY], 0.f);
    PatchMul<float>(wb, o.wb_rate, t[T_RAPID], c.rapidMul > 0.01f ? 1.f / c.rapidMul : 1.f);   // fireRate = seconds between shots
    Patch<uint8_t>(wb, o.wb_semi,  t[T_AUTO], 0);  Patch<uint8_t>(wb, o.wb_burst, t[T_AUTO], 0);
    PatchMul<int>  (wb, o.wb_dmg,    t[T_DMG], c.dmgMul);
    PatchMul<float>(wb, o.wb_dmgamt, t[T_DMG], c.dmgMul);
    PatchMul<float>(wb, o.wb_reload, t[T_FASTRELOAD], 0.2f);
    PatchMul<float>(wb, o.wb_range,    t[T_RANGE], 5.f);
    PatchMul<float>(wb, o.wb_rangeamt, t[T_RANGE], 5.f);
    Patch<uint8_t>(wb, o.wb_silent, t[T_SILENT], 1);
}

inline void Tick() {
    Cfg& c = C(); Rt& r = R(); auto& t = c.t;
    static double last = 0; double now = NowSec();
    float dt = (float)(now - last); last = now; if (dt <= 0.f || dt > 0.1f) dt = 1.f / 60.f;

    bool any = false;   for (bool b : t) any |= b;
    bool anyAct = false; for (bool b : c.act) anyAct |= b;
    static bool prevAny = false;
    if (!any && !anyAct && !prevAny) { g_status = 0; return; }
    prevAny = any;                                  // one extra pass after the last toggle is switched off = restore
    if (!Resolve(now)) { for (bool& b : c.act) b = false; return; }
    Offs& o = r.o;

    void* ui = SGet(s_ui);
    void* pl = ui ? Ptr(ui, o.ui_player) : nullptr;
    static void* lastPl = nullptr;
    if (pl != lastPl) { Orig().clear(); lastPl = pl; }   // new level / new player: drop stale pointers
    g_status = pl ? 4 : 3;

    // ---------- enemy list ----------
    void* enemies[256]; int ne = 0;
    {
        void* sp = SGet(s_sp);
        void* lst = sp ? Ptr(sp, o.sp_active) : nullptr;
        void* items = lst ? Ptr(lst, 0x10) : nullptr;
        int cnt = lst ? Rd<int>(lst, 0x18) : 0;
        if (items && cnt > 0 && cnt <= 256)
            for (int i = 0; i < cnt; i++) { void* a = Ptr(items, 0x20 + 8 * i); if (a) enemies[ne++] = a; }
    }

    // ---------- camera snapshot, ESP, radar, kill aura ----------
    Frame& fr = F(); fr.ok = false; fr.n = 0;
    if (t[T_ESP] || t[T_RADAR] || t[T_AIM] || t[T_SILENT_AIM] || t[T_AURA]) {
        BuildFrame(enemies, ne, o);
        static double nextItems = 0;
        if (t[T_ESP] && c.espItems && now >= nextItems) { nextItems = now + 1.0; RefreshItems(); }
        if (fr.ok) {
            if (t[T_ESP])   DrawEsp(c);
            if (t[T_RADAR]) DrawRadar(c);
            if (c.aimDraw && t[T_AIM])        DrawFovCircle(c, c.aimFov, 0.85f);
            if (c.aimDraw && t[T_SILENT_AIM]) DrawFovCircle(c, c.silentFov, 0.45f);
            if (c.aimLine) {
                V3 lp{0, 0, 0};
                if (t[T_AIM] && PickTarget(fr, c.aimFov, c.aimMaxDist, c.aimBone, c.aimYOff, &lp))              DrawLockLine(c, lp, true);
                else if (t[T_SILENT_AIM] && PickTarget(fr, c.silentFov, c.aimMaxDist, c.aimBone, c.aimYOff, &lp)) DrawLockLine(c, lp, false);
            }
            static double nextAura = 0;
            if (t[T_AURA] && now >= nextAura) {
                const float step = 0.25f; nextAura = now + step;
                for (int i = 0; i < fr.n; i++)
                    if (Len3(fr.t[i].pos - fr.cpos) <= c.auraRadius) HurtTarget(fr.t[i].cd, c.auraDps * step);
            }
        }
    }

    // ---------- player ----------
    if (pl) {
        void* walker = Ptr(pl, o.pl_walker);
        void* pw     = Ptr(pl, o.pl_weapons);
        void* ml     = Ptr(pl, o.pl_look);
        void* curWb  = pw ? Ptr(pw, o.pw_cur) : nullptr;

        // third person: the game ships its own TP camera (CameraControl); we just unlock and drive it
        if (void* cc = Ptr(pl, o.pl_camctl)) {
            bool on = t[T_TP];
            Patch<uint8_t>(cc, o.cc_allowtp, on, 1);
            Patch<uint8_t>(cc, o.cc_tpact,   on, 1);
            Patch<float>(cc, o.cc_minzoom,  on, 0.5f);
            Patch<float>(cc, o.cc_maxzoom,  on, 30.f);
            Patch<float>(cc, o.cc_zoomdist, on, c.tpDist);
            Patch<float>(cc, o.cc_offset,     on, c.tpSide);
            Patch<float>(cc, o.cc_offset + 4, on, c.tpHeight);
            void* pcd = Ptr(cc, o.cc_pc);
            Patch<uint8_t>(pcd, o.pc_vis, on, 1);          // show the player's body
        }
        if (ml) Patch<uint8_t>(ml, o.ml_tp, t[T_TP], 1);

        Patch<float>(pl, o.pl_maxhp, t[T_HPBOOST], c.maxHp);
        float maxhp = Rd<float>(pl, o.pl_maxhp), hp = Rd<float>(pl, o.pl_hp);
        Patch<uint8_t>(pl, o.pl_inv, t[T_GOD], 1);
        if ((t[T_INFHP] || t[T_GOD]) && hp > 0.f && hp < maxhp) Set<float>(pl, o.pl_hp, maxhp);
        if (c.act[A_HEAL] && hp > 0.f) Set<float>(pl, o.pl_hp, maxhp);
        Patch<uint8_t>(pl, o.pl_regen,  t[T_REGEN], 1);
        Patch<float>  (pl, o.pl_regrate, t[T_REGEN], c.regenRate);
        Patch<float>  (pl, o.pl_regdel,  t[T_REGEN], 0.f);
        Patch<float>  (pl, o.pl_maxreg,  t[T_REGEN], maxhp);

        if (walker) {
            PatchMul<float>(walker, o.wk_walk,   t[T_SPEED], c.speedMul);
            PatchMul<float>(walker, o.wk_sprint, t[T_SPEED], c.speedMul);
            PatchMul<float>(walker, o.wk_jump,   t[T_JUMP],  c.jumpMul);
            Patch<uint8_t>(walker, o.wk_limspr, t[T_STAMINA], 0);
            if (t[T_STAMINA]) Set<uint8_t>(walker, o.wk_stamdep, 0);
            Patch<float>(walker, o.wk_fall, t[T_NOFALL], 0.f);
            Patch<uint8_t>(walker, o.wk_prone,   t[T_MOVES], 1);  Patch<uint8_t>(walker, o.wk_ajump, t[T_MOVES], 1);
            Patch<uint8_t>(walker, o.wk_crouch,  t[T_MOVES], 1);  Patch<uint8_t>(walker, o.wk_lean,  t[T_MOVES], 1);
            Patch<uint8_t>(walker, o.wk_asprint, t[T_MOVES], 1);
        }

        if (pw) {
            void* arr = Ptr(pw, o.pw_beh);
            int n = arr ? Rd<int>(arr, 0x18) : 0; if (n < 0 || n > 64) n = 0;
            void* cur = Ptr(pw, o.pw_cur); bool curSeen = false;
            for (int i = 0; i < n; i++) { void* wb = Ptr(arr, 0x20 + 8 * i); if (wb == cur) curSeen = true; ProcessWeapon(wb, c, o); }
            if (cur && !curSeen) ProcessWeapon(cur, c, o);
        }

        // silent aim: when the current weapon fires, the shot is also credited to the best target inside the FOV
        // (camera never moves; the check does not look at walls)
        if (t[T_SILENT_AIM] && fr.ok && curWb) {
            static void* lastWb = nullptr; static double lastLf = 0.0;
            double lf = Rd<double>(curWb, o.wb_lastfire);
            if (curWb == lastWb && lf != lastLf && lf > 0.0) {
                const Tgt* tg = PickTarget(fr, c.silentFov, c.aimMaxDist, c.aimBone, c.aimYOff, nullptr);
                if (tg && (float)(rand() % 100) < c.silentChance) {
                    float dmg = Rd<float>(curWb, o.wb_dmgamt);
                    if (!(dmg > 0.f && dmg < 1e6f)) dmg = (float)Rd<int>(curWb, o.wb_dmg);
                    if (!(dmg > 0.f && dmg < 1e6f)) dmg = 25.f;
                    int pel = Rd<int>(curWb, o.wb_proj); if (pel < 1 || pel > 12) pel = 1;
                    HurtTarget(tg->cd, dmg * (float)pel);
                }
            }
            lastWb = curWb; lastLf = lf;
        }

        if (ml) {
            if (t[T_NORECOIL]) { Set<float>(ml, o.ml_recx, 0.f); Set<float>(ml, o.ml_recy, 0.f); }
            float rx = Rd<float>(ml, o.ml_rx), ry = Rd<float>(ml, o.ml_ry);
            bool touched = false;
            if (t[T_AIM] && fr.ok) {
                bool trig = c.aimMode == 0 ||
                            (c.aimMode == 1 && curWb && Rd<uint8_t>(curWb, o.wb_shoot)) ||
                            (c.aimMode == 2 && Rd<uint8_t>(pl, o.pl_zoomed));
                V3 pt{0, 0, 0};
                const Tgt* tg = trig ? PickTarget(fr, c.aimFov, c.aimMaxDist, c.aimBone, c.aimYOff, &pt) : nullptr;
                if (tg) {
                    V3 d = pt - fr.cpos; float dist = Len3(d);
                    float dyaw = WrapDeg(atan2f(d.x, d.z) * 57.29578f - atan2f(fr.fwd.x, fr.fwd.z) * 57.29578f);
                    float dpit = asinf(Clampf(d.y / dist, -1.f, 1.f)) * 57.29578f - asinf(Clampf(fr.fwd.y, -1.f, 1.f)) * 57.29578f;
                    float k = fminf(1.f, c.aimSmooth * dt);
                    rx += dyaw * k; ry += (c.invertPitch ? -1.f : 1.f) * dpit * k; touched = true;
                }
            }
            if (t[T_SPIN]) { rx += (c.spinReverse ? -1.f : 1.f) * c.spinDps * dt; touched = true; }
            if (t[T_WOBBLE]) {
                float w = 6.2831853f * c.wobbleFreq, ph = (float)now;
                ry += cosf(ph * w) * c.wobbleAmp * w * dt;                    // pitch sways +-amp degrees
                rx += cosf(ph * w * 0.71f) * c.wobbleAmp * 0.6f * w * 0.71f * dt;  // yaw drifts slower
                touched = true;
            }
            if (touched) {
                rx = fmodf(rx, 360.f); if (rx > 180.f) rx -= 360.f; if (rx < -180.f) rx += 360.f;
                float mn = Rd<float>(ml, o.ml_miny), mx = Rd<float>(ml, o.ml_maxy);
                if (mn > -179.f && mx < 179.f && mn < mx) { if (ry < mn) ry = mn; if (ry > mx) ry = mx; }
                Set<float>(ml, o.ml_rx, rx); Set<float>(ml, o.ml_ry, ry);
            }
        }
    }

    // ---------- enemies ----------
    static double nextScale = 0; bool doScale = now >= nextScale; if (doScale) nextScale = now + 0.2;
    static std::unordered_map<void*, V3> scaleOrig;
    if (scaleOrig.size() > 2048) scaleOrig.clear();
    for (int i = 0; i < ne; i++) {
        void* ai = enemies[i]; void* cd = Ptr(ai, o.ai_cd);
        if (cd) {
            if (t[T_E_ONEHIT] && Rd<float>(cd, o.cd_hp) > 1.f) Set<float>(cd, o.cd_hp, 1.f);
            if (c.act[A_KILLALL]) {
                if (r.dieM && r.invoke && r.m_params && r.m_params(r.dieM) == 0) { void* exc = nullptr; r.invoke(r.dieM, cd, nullptr, &exc); }
                else Set<float>(cd, o.cd_hp, 0.f);
            }
            void* tr = Ptr(cd, o.cd_tr);
            if (tr && doScale && CanScale()) {
                auto it = scaleOrig.find(tr);
                if (t[T_E_SCALE]) {
                    V3 base;
                    if (it == scaleOrig.end()) { if (!GetScale(tr, base)) continue; scaleOrig[tr] = base; } else base = it->second;
                    SetScale(tr, V3{base.x * c.enemyScale, base.y * c.enemyScale, base.z * c.enemyScale});
                } else if (it != scaleOrig.end()) { SetScale(tr, it->second); scaleOrig.erase(it); }
            }
        }
        Patch<float>(ai, o.ai_shoot,  t[T_E_PACIFY], 0.f);  Patch<float>(ai, o.ai_attack, t[T_E_PACIFY], 0.f);
        Patch<float>(ai, o.ai_attamt, t[T_E_PACIFY], 0.f);  Patch<float>(ai, o.ai_listen, t[T_E_PACIFY], 0.f);
        PatchMul<float>(ai, o.ai_run,  t[T_E_SLOW], c.enemySpeed);
        PatchMul<float>(ai, o.ai_walk, t[T_E_SLOW], c.enemySpeed);
    }

    // ---------- level / items ----------
    if (c.act[A_WIN]) { void* ec = SGet(s_ec); if (ec) Set<int>(ec, o.ec_left, 0); }
    void* ds = SGet(s_ds);
    if (ds) {
        if (t[T_PACKS]) {
            if (Rd<int>(ds, o.ds_packs) < 99) Set<int>(ds, o.ds_packs, 99);
            if (Rd<int>(ds, o.ds_gren)  < 99) Set<int>(ds, o.ds_gren, 99);
            if (Rd<int>(ds, o.ds_spins) < 99) Set<int>(ds, o.ds_spins, 99);
        }
        if (c.act[A_COINS]) Set<float>(ds, o.ds_total, Rd<float>(ds, o.ds_total) + 100000.f);
    }
    if (c.act[A_UNLOCK] || c.act[A_FREEPRICE]) {
        void* ws = SGet(s_ws); void* arr = ws ? Ptr(ws, o.ws_all) : nullptr;
        int n = arr ? Rd<int>(arr, 0x18) : 0; if (n < 0 || n > 256) n = 0;
        for (int i = 0; i < n; i++) {
            void* w = Ptr(arr, 0x20 + 8 * i); if (!w) continue;
            if (c.act[A_UNLOCK])    Set<uint8_t>(w, o.wp_locked, 0);
            if (c.act[A_FREEPRICE]) Set<float>(w, o.wp_price, 0.f);
        }
        if (ws && c.act[A_UNLOCK] && n > 0) Set<int>(ws, o.ws_unl, n);
    }

    // ---------- world ----------
    static bool tsOn = false;
    if (r.setTimeScale) {
        if (t[T_GAMESPEED]) { r.setTimeScale(c.gameSpeed); tsOn = true; }
        else if (tsOn)      { r.setTimeScale(1.f); tsOn = false; }
    }
    static bool gravOn = false; static V3 gravOrig{0.f, -9.81f, 0.f};
    if (t[T_GRAV] && (r.setGravInj || r.setGravVal)) {
        if (!gravOn) {
            gravOn = true;
            if (r.getGravInj) r.getGravInj(&gravOrig); else if (r.getGravVal) gravOrig = r.getGravVal();
        }
        V3 g{0.f, c.gravY, 0.f};
        if (r.setGravInj) r.setGravInj(&g); else r.setGravVal(g);
    } else if (gravOn) {
        gravOn = false;
        V3 g = gravOrig;
        if (r.setGravInj) r.setGravInj(&g); else if (r.setGravVal) r.setGravVal(g);
    }

    // ---------- camera FOV ----------
    {
        static bool fovOn = false; static float fovOrig = 60.f;
        if (t[T_FOV] && r.mSetFov && r.mGetFov) {
            void* cam = MainCam();
            if (Valid(cam)) {
                if (!fovOn) { CamFloat(r.mGetFov, cam, fovOrig); fovOn = true; }
                float v = c.fovVal; void* a[1] = { &v }; Inv(r.mSetFov, cam, a);
            }
        } else if (fovOn) {
            void* cam = MainCam();
            if (Valid(cam)) { float v = fovOrig; void* a[1] = { &v }; Inv(r.mSetFov, cam, a); }
            fovOn = false;
        }
    }

    // ---------- top pill: A = enemies alive, B = player HP ----------
    if (t[T_PILL]) {
        ArssMenu::S().countA = ne;
        ArssMenu::S().countB = pl ? (int)Rd<float>(pl, o.pl_hp) : 0;
    }
    for (bool& b : c.act) b = false;
}

inline const char* StatusText() {
    switch (g_status) {
        case 1:  return "il2cpp API not found";
        case 2:  return "Waiting for game...";
        case 3:  return "Ready - no player (open a level)";
        case 4:  return "Ready - player found";
        default: return "Idle";
    }
}
} // namespace Game

// ---------------- style ----------------
inline void ApplyStyle() {
    ImGuiStyle& s = ImGui::GetStyle();
    s.WindowRounding = 16.f;  s.ChildRounding = 12.f;  s.FrameRounding = 7.f;
    s.PopupRounding  = 10.f;  s.GrabRounding  = 9.f;   s.ScrollbarRounding = 8.f;
    s.WindowBorderSize = 1.f; s.ChildBorderSize = 1.f; s.FrameBorderSize = 0.f; s.PopupBorderSize = 1.f;
    s.WindowPadding = ImVec2(12, 10);  s.FramePadding = ImVec2(7, 5);
    s.ItemSpacing = ImVec2(10, 9);     s.ItemInnerSpacing = ImVec2(8, 6);
    s.ScrollbarSize = 12.f;             s.GrabMinSize = 14.f;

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
}

// ---------------- widgets ----------------
inline bool Switch(const char* id, bool* v) {
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetCursorScreenPos();
    const float w = 44.f, h = 22.f;
    ImGui::InvisibleButton(id, ImVec2(w, h));
    bool changed = false;
    if (ImGui::IsItemClicked()) { *v = !*v; changed = true; }
    ImU32 bg   = *v ? ImGui::GetColorU32(kAccent) : IM_COL32(225, 225, 235, 255);
    ImU32 knob = *v ? IM_COL32(255, 255, 255, 255) : IM_COL32(20, 20, 32, 255);
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h), bg, h * 0.5f);
    float kx = *v ? p.x + w - h * 0.5f : p.x + h * 0.5f;
    dl->AddCircleFilled(ImVec2(kx, p.y + h * 0.5f), h * 0.5f - 4.f, knob, 20);
    return changed;
}

inline bool SliderRow(const char* label, float* v, float mn, float mx, const char* fmt) {
    ImGui::PushID(label);
    ImGui::SetNextItemWidth(ImGui::GetContentRegionAvail().x * 0.52f);
    bool r = ImGui::SliderFloat("##s", v, mn, mx, fmt);
    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);
    ImGui::PopID();
    return r;
}

inline bool ComboRow(const char* label, int* cur, const char* const* items, int n, float frac = 0.52f) {
    ImGui::PushID(label);
    ImGui::SetNextItemWidth(ImGui::GetContentRegionAvail().x * frac);
    bool r = ImGui::Combo("##c", cur, items, n);
    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);
    ImGui::PopID();
    return r;
}

inline void ColorRow(const char* label, float* c) {
    ImGui::PushID(label);
    ImVec4 col(c[0], c[1], c[2], 1.f);
    if (ImGui::ColorButton("##b", col, ImGuiColorEditFlags_NoAlpha | ImGuiColorEditFlags_NoTooltip, ImVec2(28, 28)))
        ImGui::OpenPopup("##p");
    ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted(label);
    if (ImGui::BeginPopup("##p")) {
        ImGui::ColorPicker3("##pick", c, ImGuiColorEditFlags_NoSidePreview | ImGuiColorEditFlags_NoSmallPreview);
        ImGui::EndPopup();
    }
    ImGui::PopID();
}

inline bool TabButton(const char* label, bool sel, ImVec2 size) {
    ImGui::PushStyleVar(ImGuiStyleVar_FrameRounding, 10.f);
    ImGui::PushStyleColor(ImGuiCol_Button,        sel ? kAccent : ImVec4(0, 0, 0, 0));
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered, sel ? kAccent : ImVec4(1, 1, 1, 0.06f));
    ImGui::PushStyleColor(ImGuiCol_ButtonActive,  kAccent);
    ImGui::PushStyleColor(ImGuiCol_Text, sel ? ImVec4(1, 1, 1, 1) : ImVec4(0.72f, 0.72f, 0.82f, 1));
    bool r = ImGui::Button(label, size);
    ImGui::PopStyleColor(4);
    ImGui::PopStyleVar();
    return r;
}

inline void BeginPanel(const char* title, float width) {
    ImGui::BeginChild(title, ImVec2(width, 0),
        ImGuiChildFlags_Borders | ImGuiChildFlags_AlwaysUseWindowPadding | ImGuiChildFlags_AutoResizeY,
        ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse);
    ImDrawList* dl = ImGui::GetWindowDrawList();
    ImVec2 p = ImGui::GetWindowPos();
    float w = ImGui::GetWindowSize().x;
    ImU32 c1 = ImGui::GetColorU32(kAccent), c2 = ImGui::GetColorU32(kAccent2);
    dl->AddRectFilledMultiColor(ImVec2(p.x + 14, p.y), ImVec2(p.x + w - 14, p.y + 2.f), c1, c2, c2, c1);
    ImGui::SetWindowFontScale(0.80f);
    ImGui::TextColored(ImVec4(0.88f, 0.88f, 0.96f, 1), "%s", title);
    ImGui::SetWindowFontScale(1.0f);
    ImGui::Spacing();
}
inline void EndPanel() { ImGui::EndChild(); }

// ---------------- pages ----------------
template <typename L, typename R>
inline void TwoCols(float avail, L left, R right) {
    if (avail >= 470.f) {
        float cw = floorf((avail - 12.f) * 0.5f);
        ImGui::BeginGroup(); left(cw);  ImGui::EndGroup();
        ImGui::SameLine(0, 12);
        ImGui::BeginGroup(); right(cw); ImGui::EndGroup();
    } else { left(avail); right(avail); }
}

inline void PageRadar(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("RADAR DISPLAY", w);
            ImGui::Checkbox("Enable Radar", &s.enableRadar);
            static const char* modes[] = {"In-Game (HUD Sync)", "Standalone", "Overlay"};
            ComboRow("Radar Mode", &s.radarMode, modes, 3);
            SliderRow("Marker Dot Size", &s.markerDot, 0.5f, 3.0f, "%.2fx");
            ImGui::Checkbox("Offscreen Arrows", &s.offscreenArrows);
            SliderRow("Arrow Size", &s.arrowSize, 2.f, 20.f, "%.1f");
            ImGui::Checkbox("Show Crosshair", &s.showCrosshair);
            SliderRow("Crosshair Thickness", &s.crosshairThick, 0.5f, 5.f, "%.1f px");
            EndPanel();

            BeginPanel("MAP REPOSITORY UPDATER", w);
            ImGui::PushTextWrapPos(0.f);
            ImGui::TextColored(kMuted, "Maps are synced directly with GitHub");
            ImGui::TextColored(kMuted, "Anyqwer/mapname.");
            ImGui::TextColored(kStatus, "Status: Maps are up to date");
            ImGui::PopTextWrapPos();
            if (ImGui::Button("Sync & Download Maps from GitHub", ImVec2(-1, 34))) {
                // TODO: start your map sync here
            }
            EndPanel();
        },
        [&](float w) {
            BeginPanel("RADAR COLORS", w);
            static const char* cm[] = {"Team Colors", "Static", "Health"};
            ComboRow("Color Mode", &s.colorMode, cm, 3, 0.56f);
            ImGui::Checkbox("Enemy Border Outline", &s.enemyBorder);
            SliderRow("Border Thickness", &s.borderThick, 0.5f, 6.f, "%.1f");
            ImGui::PushTextWrapPos(0.f);
            ImGui::TextColored(kMuted, "Teammates and enemies tinted using competitive palette.");
            ImGui::PopTextWrapPos();
            ColorRow("Crosshair Color", s.crosshairCol);
            ColorRow("Enemy Border Color", s.enemyBorderCol);
            EndPanel();

            BeginPanel("ELEMENTS & ICONS", w);
            ImGui::Checkbox("Show Player Names", &s.showNames);
            ImGui::Checkbox("Show Player Health Bars", &s.showHealth);
            ImGui::Checkbox("Show Bomb & Defusal State", &s.showBomb);
            ImGui::Checkbox("Show Dropped Defuse Kits", &s.showKits);
            SliderRow("Radar Info Scale", &s.infoScale, 0.5f, 2.f, "%.2fx");
            EndPanel();
        });
}

inline void PageTrigger(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("TRIGGER", w);
            ImGui::Checkbox("Enable Trigger", &s.triggerEnable);
            SliderRow("Delay", &s.triggerDelay, 0.f, 200.f, "%.0f ms");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("BHOP", w);
            ImGui::Checkbox("Enable Bhop", &s.bhopEnable);
            ImGui::Checkbox("Auto Strafe", &s.autoStrafe);
            EndPanel();
        });
}

inline void PageHud(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("HUD WIDGETS", w);
            ImGui::Checkbox("Watermark", &s.hudWatermark);
            ImGui::Checkbox("Keybind List", &s.hudKeybinds);
            ImGui::Checkbox("Spectator List", &s.hudSpectators);
            EndPanel();
        },
        [&](float w) {
            BeginPanel("LAYOUT", w);
            SliderRow("HUD Scale", &s.hudScale, 0.5f, 2.f, "%.2fx");
            EndPanel();
        });
}


// ---------------- toolkit UI pages ----------------
inline void Tog(const char* label, int idx) { ImGui::Checkbox(label, &Game::C().t[idx]); }
inline void ActBtn(const char* label, int idx) { if (ImGui::Button(label, ImVec2(-1, 32))) Game::C().act[idx] = true; }
inline void Note(const char* txt) { ImGui::PushTextWrapPos(0.f); ImGui::TextColored(kMuted, "%s", txt); ImGui::PopTextWrapPos(); }

inline void PagePlayer(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("STATUS", w);
            ImGui::TextColored(Game::g_status == 4 ? kStatus : kMuted, "%s", Game::StatusText());
            Tog("Live info in top pill", Game::T_PILL);
            Note("Pill: enemies alive | your HP");
            EndPanel();
            BeginPanel("SURVIVAL", w);
            Tog("God Mode", Game::T_GOD);
            Tog("Infinite Health", Game::T_INFHP);
            Tog("Health Regen", Game::T_REGEN);
            SliderRow("Regen / sec", &c.regenRate, 1.f, 200.f, "%.0f");
            Tog("Max HP Boost", Game::T_HPBOOST);
            SliderRow("Max HP", &c.maxHp, 100.f, 5000.f, "%.0f");
            ActBtn("Heal Now", Game::A_HEAL);
            EndPanel();
        },
        [&](float w) {
            BeginPanel("MOVEMENT", w);
            Tog("Speed Hack", Game::T_SPEED);
            SliderRow("Speed x", &c.speedMul, 1.f, 6.f, "%.1fx");
            Tog("Super Jump", Game::T_JUMP);
            SliderRow("Jump x", &c.jumpMul, 1.f, 6.f, "%.1fx");
            Tog("Infinite Stamina", Game::T_STAMINA);
            Tog("No Fall Damage", Game::T_NOFALL);
            Tog("Allow All Moves", Game::T_MOVES);
            Note("Prone / crouch / lean / jump / sprint always allowed");
            EndPanel();
        });
}

inline void PageWeapon(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("AMMO & FIRE", w);
            Tog("Infinite Ammo", Game::T_AMMO);
            Tog("Rapid Fire", Game::T_RAPID);
            SliderRow("Fire rate x", &c.rapidMul, 1.f, 10.f, "%.1fx");
            Tog("Full Auto", Game::T_AUTO);
            Tog("Fast Reload", Game::T_FASTRELOAD);
            Tog("Silent Shots", Game::T_SILENT);
            EndPanel();
        },
        [&](float w) {
            BeginPanel("ACCURACY", w);
            Tog("No Recoil", Game::T_NORECOIL);
            Tog("No Spread", Game::T_NOSPREAD);
            Tog("No Weapon Sway", Game::T_NOSWAY);
            EndPanel();
            BeginPanel("DAMAGE", w);
            Tog("Damage Multiplier", Game::T_DMG);
            SliderRow("Damage x", &c.dmgMul, 1.f, 100.f, "%.0fx");
            Tog("Long Range (x5)", Game::T_RANGE);
            EndPanel();
        });
}

inline void PageEnemy(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("ENEMY CONTROL", w);
            Tog("One-Hit Kill", Game::T_E_ONEHIT);
            Tog("Pacify (can't see/shoot/hear)", Game::T_E_PACIFY);
            Tog("Slow Enemies", Game::T_E_SLOW);
            SliderRow("Enemy speed x", &c.enemySpeed, 0.f, 2.f, "%.2fx");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("ACTIONS", w);
            ActBtn("Kill All Enemies", Game::A_KILLALL);
            ActBtn("Complete Objective", Game::A_WIN);
            Note("Complete = set enemies-left to 0");
            EndPanel();
            BeginPanel("SIZE", w);
            Tog("Resize Enemies", Game::T_E_SCALE);
            SliderRow("Scale", &c.enemyScale, 0.1f, 4.f, "%.2fx");
            EndPanel();
        });
}

inline void PageFun(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("SPIN", w);
            Tog("Spin Around", Game::T_SPIN);
            SliderRow("Deg / sec", &c.spinDps, 30.f, 2880.f, "%.0f");
            ImGui::Checkbox("Reverse direction", &c.spinReverse);
            EndPanel();
            BeginPanel("DRUNK CAM", w);
            Tog("Wobble View", Game::T_WOBBLE);
            SliderRow("Amount", &c.wobbleAmp, 1.f, 45.f, "%.0f deg");
            SliderRow("Speed", &c.wobbleFreq, 0.1f, 4.f, "%.1f Hz");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("TIME", w);
            Tog("Game Speed", Game::T_GAMESPEED);
            SliderRow("Time scale", &c.gameSpeed, 0.05f, 5.f, "%.2fx");
            if (ImGui::Button("Slow-mo", ImVec2(0, 30))) { c.gameSpeed = 0.3f; c.t[Game::T_GAMESPEED] = true; }
            ImGui::SameLine();
            if (ImGui::Button("Normal", ImVec2(0, 30))) { c.gameSpeed = 1.f; }
            ImGui::SameLine();
            if (ImGui::Button("Fast", ImVec2(0, 30))) { c.gameSpeed = 2.5f; c.t[Game::T_GAMESPEED] = true; }
            EndPanel();
            BeginPanel("GRAVITY", w);
            Tog("Custom Gravity", Game::T_GRAV);
            SliderRow("Gravity Y", &c.gravY, -30.f, 20.f, "%.1f");
            if (ImGui::Button("Moon", ImVec2(0, 30))) { c.gravY = -1.6f; c.t[Game::T_GRAV] = true; }
            ImGui::SameLine();
            if (ImGui::Button("Zero-G", ImVec2(0, 30))) { c.gravY = 0.f; c.t[Game::T_GRAV] = true; }
            ImGui::SameLine();
            if (ImGui::Button("Heavy", ImVec2(0, 30))) { c.gravY = -30.f; c.t[Game::T_GRAV] = true; }
            EndPanel();
        });
}

inline void PageItems(float avail) {
    TwoCols(avail,
        [&](float w) {
            BeginPanel("INVENTORY", w);
            Tog("Infinite Health Packs / Grenades / Spins", Game::T_PACKS);
            ActBtn("+100,000 Coins / Score", Game::A_COINS);
            Note("Adds to Data_Store.totalScore");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("WEAPON SHOP", w);
            ActBtn("Unlock All Weapons", Game::A_UNLOCK);
            ActBtn("Make All Weapons Free", Game::A_FREEPRICE);
            EndPanel();
        });
}

inline void PageEsp(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("ESP", w);
            Tog("Enable ESP", Game::T_ESP);
            ImGui::Checkbox("Box", &c.espBox);
            ImGui::Checkbox("Snaplines", &c.espLine);
            ImGui::Checkbox("Health Bar", &c.espHp);
            ImGui::Checkbox("Distance", &c.espDist);
            ImGui::Checkbox("Name Tag", &c.espName);
            ImGui::Checkbox("Item ESP (health / ammo / weapons)", &c.espItems);
            SliderRow("Max distance", &c.espMaxDist, 10.f, 300.f, "%.0f m");
            ImGui::TextColored(Game::R().mW2S ? kStatus : kMuted, "%s",
                               Game::R().mW2S ? "World-to-screen: OK" : "World-to-screen: waiting for game...");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("COLORS", w);
            ColorRow("Enemy", c.espCol);
            ColorRow("Items", c.itemCol);
            ColorRow("Aim FOV circle", c.aimCol);
            EndPanel();
            BeginPanel("RADAR", w);
            Tog("Enable Radar", Game::T_RADAR);
            SliderRow("Size", &c.radarSize, 70.f, 220.f, "%.0f px");
            SliderRow("Range", &c.radarRange, 10.f, 150.f, "%.0f m");
            EndPanel();
        });
}

inline void PageAim(float avail) {
    Game::Cfg& c = Game::C();
    static const char* modes[] = {"Always", "While firing", "While aiming (ADS)"};
    static const char* bones[] = {"Head", "Chest", "Body"};
    TwoCols(avail,
        [&](float w) {
            BeginPanel("AIMBOT", w);
            Tog("Enable Aimbot", Game::T_AIM);
            ComboRow("Active", &c.aimMode, modes, 3);
            ComboRow("Target", &c.aimBone, bones, 3);
            SliderRow("FOV", &c.aimFov, 1.f, 60.f, "%.0f deg");
            SliderRow("Smooth", &c.aimSmooth, 1.f, 40.f, "%.0f");
            SliderRow("Max distance", &c.aimMaxDist, 10.f, 300.f, "%.0f m");
            SliderRow("Height offset", &c.aimYOff, -1.f, 1.f, "%.2f m");
            ImGui::Checkbox("Invert pitch (if it aims up/down wrong)", &c.invertPitch);
            ImGui::Checkbox("Draw FOV circle", &c.aimDraw);
            ImGui::Checkbox("Line to locked target", &c.aimLine);
            EndPanel();
        },
        [&](float w) {
            BeginPanel("SILENT AIM", w);
            Tog("Enable Silent Aim", Game::T_SILENT_AIM);
            SliderRow("FOV", &c.silentFov, 1.f, 80.f, "%.0f deg");
            SliderRow("Hit chance", &c.silentChance, 5.f, 100.f, "%.0f %%");
            Note("Camera does not move. Every shot is also applied to the best enemy inside the FOV. Does not check walls.");
            EndPanel();
            BeginPanel("KILL AURA", w);
            Tog("Enable Kill Aura", Game::T_AURA);
            SliderRow("Radius", &c.auraRadius, 2.f, 60.f, "%.0f m");
            SliderRow("Damage / sec", &c.auraDps, 10.f, 2000.f, "%.0f");
            EndPanel();
        });
}

inline void PageView(float avail) {
    Game::Cfg& c = Game::C();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("THIRD PERSON", w);
            Tog("Third Person View", Game::T_TP);
            SliderRow("Distance", &c.tpDist, 1.f, 15.f, "%.1f m");
            SliderRow("Side offset", &c.tpSide, -2.f, 2.f, "%.2f");
            SliderRow("Height offset", &c.tpHeight, -1.f, 2.f, "%.2f");
            Note("Uses the game's own third-person camera. Switch it off to go back to first person.");
            EndPanel();
        },
        [&](float w) {
            BeginPanel("FIELD OF VIEW", w);
            Tog("FOV Changer", Game::T_FOV);
            SliderRow("FOV", &c.fovVal, 40.f, 140.f, "%.0f deg");
            if (ImGui::Button("60", ImVec2(0, 30))) { c.fovVal = 60.f; }
            ImGui::SameLine();
            if (ImGui::Button("90", ImVec2(0, 30))) { c.fovVal = 90.f; }
            ImGui::SameLine();
            if (ImGui::Button("120", ImVec2(0, 30))) { c.fovVal = 120.f; }
            Note("While on, it overrides the zoom FOV when aiming down sights.");
            EndPanel();
        });
}

inline void PageSettings(float avail) {
    State& s = S();
    TwoCols(avail,
        [&](float w) {
            BeginPanel("SETTINGS", w);
            ImGui::Checkbox("Show Top Pill", &s.showPill);
            ImGui::Checkbox("Save Config On Exit", &s.saveOnExit);
            SliderRow("Menu Opacity", &s.menuAlpha, 0.4f, 1.f, "%.2f");
            ImGui::PushID("uiscale");
            ImGui::SetNextItemWidth(ImGui::GetContentRegionAvail().x * 0.52f);
            ImGui::SliderFloat("##s", &s.uiPending, 0.5f, 1.3f, "%.2fx");
            if (ImGui::IsItemDeactivatedAfterEdit()) s.uiScale = s.uiPending;
            ImGui::SameLine(); ImGui::AlignTextToFramePadding(); ImGui::TextUnformatted("UI Size");
            ImGui::PopID();
            ImGui::Separator();
            ImGui::Checkbox("Remove Ads", &s.removeAds);
            ImGui::TextColored(s.removeAds && AdKill::g_status == 3 ? kStatus : kMuted, "%s", AdKill::StatusText());
            if (ImGui::Button("Hide Menu", ImVec2(-1, 34))) s.open = false;
            EndPanel();
        },
        [&](float w) {
            BeginPanel("ABOUT", w);
            ImGui::TextColored(kMuted, "ARSS Radar UI");
            ImGui::TextColored(kMuted, "ImGui + Metal / iOS dylib");
            EndPanel();
        });
}

// ---------------- top-center pill: [avatar] • A • B  (tap = open/close menu) ----------------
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

    const float h = 46.f, av = 32.f, pad = 8.f, gap = 22.f, dotW = 6.f, dotG = 10.f;
    float w = pad + av + gap + dotW + dotG + ta + gap + dotW + dotG + tb + gap;
    float y = g_safeTop + 6.f;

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

    ImU32 acc = ImGui::GetColorU32(kAccent);
    // body + border (glows when menu is open)
    dl->AddRectFilled(p, ImVec2(p.x + w, p.y + h),
                      pressed ? IM_COL32(26, 20, 48, 242) : IM_COL32(11, 10, 22, 238), h * 0.5f);
    if (s.open)
        dl->AddRect(ImVec2(p.x - 1, p.y - 1), ImVec2(p.x + w + 1, p.y + h + 1),
                    IM_COL32(124, 77, 255, 70), h * 0.5f, 0, 3.f);
    dl->AddRect(p, ImVec2(p.x + w, p.y + h), s.open ? acc : IM_COL32(124, 77, 255, 150), h * 0.5f, 0, 1.5f);

    float cy = p.y + h * 0.5f;
    float x = p.x + pad;

    // avatar (KZ logo, rounded square)
    ImVec2 a0(x, cy - av * 0.5f), a1(x + av, cy + av * 0.5f);
    dl->AddRectFilled(a0, a1, IM_COL32(8, 6, 16, 255), 10.f);
    if (g_logo) {
        dl->AddImageRounded(g_logo, a0, a1, ImVec2(0, 0), ImVec2(1, 1), IM_COL32_WHITE, 10.f);
    } else {
        ImVec2 lc(x + av * 0.5f, cy);
        dl->AddTriangleFilled(ImVec2(lc.x, lc.y - 10), ImVec2(lc.x - 9, lc.y + 8), ImVec2(lc.x + 9, lc.y + 8), acc);
    }
    dl->AddRect(a0, a1, IM_COL32(124, 77, 255, 140), 10.f, 0, 1.2f);
    x += av + gap;

    ImU32 dotCol = IM_COL32(150, 110, 255, 255);
    ImU32 txtCol = IM_COL32(244, 244, 252, 255);

    // • A
    dl->AddCircleFilled(ImVec2(x + dotW * 0.5f, cy), 2.6f, dotCol, 12);
    x += dotW + dotG;
    dl->AddText(font, fs * cs, ImVec2(x, cy - th * 0.5f), txtCol, a);
    x += ta + gap;

    // • B
    dl->AddCircleFilled(ImVec2(x + dotW * 0.5f, cy), 2.6f, dotCol, 12);
    x += dotW + dotG;
    dl->AddText(font, fs * cs, ImVec2(x, cy - th * 0.5f), txtCol, b);

    ImGui::End();
    ImGui::PopStyleVar(2);
    return y + h;
}

// ---------------- main menu ----------------
inline void Draw() {
    ImGuiIO& io = ImGui::GetIO();
    State& s = S();

    AdKill::Tick(s.removeAds);
    Game::Tick();
    float top = DrawPill();
    top = (top > 0.f) ? top + 6.f : 10.f;
    if (!s.open) return;

    float mw = fminf(720.f, io.DisplaySize.x - 20.f);
    float mh = fminf(430.f, io.DisplaySize.y - top - 10.f);
    ImGui::SetNextWindowSize(ImVec2(mw, mh), ImGuiCond_Always);
    ImGui::SetNextWindowPos(ImVec2(io.DisplaySize.x * 0.5f, top), ImGuiCond_FirstUseEver, ImVec2(0.5f, 0.f));
    ImGui::SetNextWindowBgAlpha(s.menuAlpha);

    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(0, 0));
    ImGui::Begin("##arss", nullptr,
        ImGuiWindowFlags_NoTitleBar | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoMove |
        ImGuiWindowFlags_NoScrollbar | ImGuiWindowFlags_NoScrollWithMouse |
        ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoSavedSettings);
    ImGui::PopStyleVar();

    ImVec2 wp = ImGui::GetWindowPos(), ws = ImGui::GetWindowSize();
    ImDrawList* dl = ImGui::GetWindowDrawList();
    const float headerH = 58.f;

    // drag area
    ImGui::SetCursorPos(ImVec2(0, 0));
    ImGui::SetNextItemAllowOverlap();
    ImGui::InvisibleButton("##drag", ImVec2(ws.x, headerH));
    if (ImGui::IsItemActive()) {
        ImVec2 np(wp.x + io.MouseDelta.x, wp.y + io.MouseDelta.y);
        np.x = ImClamp(np.x, -ws.x + 90.f, io.DisplaySize.x - 90.f);
        np.y = ImClamp(np.y, 0.f, io.DisplaySize.y - 40.f);
        ImGui::SetWindowPos(np);
    }

    // logo + title
    {
        ImVec2 a0(wp.x + 14, wp.y + 11), a1(wp.x + 50, wp.y + 47);
        if (g_logo) {
            dl->AddImageRounded(g_logo, a0, a1, ImVec2(0, 0), ImVec2(1, 1), IM_COL32_WHITE, 9.f);
        } else {
            ImVec2 lc(wp.x + 32, wp.y + 29);
            dl->AddTriangleFilled(ImVec2(lc.x, lc.y - 14), ImVec2(lc.x - 13, lc.y + 12), ImVec2(lc.x + 13, lc.y + 12),
                                  ImGui::GetColorU32(ImVec4(0.42f, 0.28f, 0.85f, 1)));
        }
    }
    ImGui::SetCursorPos(ImVec2(60, 11));
    ImGui::SetWindowFontScale(1.15f);
    ImGui::TextUnformatted("Any ^-^");
    ImGui::SetWindowFontScale(0.72f);
    ImGui::SetCursorPos(ImVec2(60, 35));
    ImGui::TextColored(kMuted, "OFFLINE FPS TOOLKIT");
    ImGui::SetWindowFontScale(1.0f);

    // Anti-OBS
    ImGui::SetCursorPos(ImVec2(ws.x - 142, 20));
    ImGui::TextColored(ImVec4(0.85f, 0.85f, 0.92f, 1), "Anti-OBS");
    ImGui::SetCursorPos(ImVec2(ws.x - 66, 18));
    Switch("##antiobs", &s.antiOBS);
    dl->AddLine(ImVec2(wp.x, wp.y + headerH), ImVec2(wp.x + ws.x, wp.y + headerH), IM_COL32(255, 255, 255, 18));

    // sidebar
    const float sideW = 150.f, pad = 14.f;
    ImGui::SetCursorPos(ImVec2(pad, headerH + 14));
    ImGui::BeginChild("##side", ImVec2(sideW, ws.y - headerH - 28), false,
                      ImGuiWindowFlags_NoBackground);
    static const char* tabs[] = {"PLAYER", "WEAPON", "ENEMIES", "ESP / RADAR", "AIM", "VIEW / 3RD PERSON",
                                 "FUN / WEIRD", "ITEMS & UNLOCK", "SETTINGS / MISC"};
    const int nTabs = 9;
    bool sideDrag = io.MouseDragMaxDistanceSqr[0] > 36.f;     // finger dragged -> scroll, do not switch tab
    if (ImGui::IsWindowHovered(ImGuiHoveredFlags_ChildWindows) && ImGui::IsMouseDragging(0, 6.f))
        ImGui::SetScrollY(ImGui::GetScrollY() - io.MouseDelta.y);
    for (int i = 0; i < nTabs; i++)
        if (TabButton(tabs[i], s.tab == i, ImVec2(-1, 36)) && !sideDrag) s.tab = i;
    ImGui::EndChild();

    // content (touch-drag scroll)
    ImGui::SetCursorPos(ImVec2(pad + sideW + 10, headerH + 14));
    float cw = ws.x - (pad + sideW + 10) - pad;
    ImGui::BeginChild("##content", ImVec2(cw, ws.y - headerH - 28), false, ImGuiWindowFlags_NoBackground);
    if (ImGui::IsWindowHovered(ImGuiHoveredFlags_ChildWindows) && !ImGui::IsAnyItemActive() &&
        ImGui::IsMouseDragging(0, 6.f))
        ImGui::SetScrollY(ImGui::GetScrollY() - io.MouseDelta.y);

    float avail = ImGui::GetContentRegionAvail().x - 6.f;
    switch (s.tab) {
        case 0: PagePlayer(avail);    break;
        case 1: PageWeapon(avail);    break;
        case 2: PageEnemy(avail);     break;
        case 3: PageEsp(avail);       break;
        case 4: PageAim(avail);       break;
        case 5: PageView(avail);      break;
        case 6: PageFun(avail);       break;
        case 7: PageItems(avail);     break;
        default: PageSettings(avail); break;
    }
    ImGui::Dummy(ImVec2(0, 6));
    ImGui::EndChild();
    ImGui::End();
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
            font = io.Fonts->AddFontFromFileTTF(path, 15.0f * sc);
            if (font) break;
        }
    }
    if (!font) {
        ImFontConfig cfg; cfg.SizePixels = 15.0f * sc;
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
    float u = ArssMenu::S().uiScale; if (u < 0.4f) u = 0.4f;
    io.DisplaySize = ImVec2(view.bounds.size.width / u, view.bounds.size.height / u);
    io.DisplayFramebufferScale = ImVec2(sc * u, sc * u);
    ArssMenu::g_safeTop = (float)view.safeAreaInsets.top / u;

    // menu open: 60fps, only pill showing: 30fps (saves battery)
    NSInteger want = (ArssMenu::S().open || ArssMenu::Game::NeedFast()) ? 60 : 30;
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
    float u = ArssMenu::S().uiScale; if (u < 0.4f) u = 0.4f;
    io.AddMousePosEvent((float)p.x / u, (float)p.y / u);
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
    float u = ArssMenu::S().uiScale; if (u < 0.4f) u = 0.4f;
    if (!ArssMenu::HitTest((float)point.x / u, (float)point.y / u)) return nil;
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
