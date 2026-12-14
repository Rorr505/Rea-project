// ============================================================
//  EspCore.h  v2  -  ESP settings + overlay renderer + game-data slots
//
//  ติดตั้งแล้วในไฟล์ Tweak_UI_ESP (include ภายใน namespace ArssMenu, ก่อน DrawPill)
//    - ข้อความเมนู (MENU_STRINGS) เพิ่มแล้ว
//    - Draw() เรียก  DrawEsp(top)  และ  if (g_espActive) g_fast = true  แล้ว
//
//  EspFetch() เขียนแล้ว (หัวข้อ C)   ตาราง offset/RVA อยู่หัวข้อ B   |   kEspDemo = ค่าเริ่มต้นของโหมดจำลอง
//  การตั้งค่าบันทึกอัตโนมัติ (NSUserDefaults)
// ============================================================
#pragma once
// NOTE: included INSIDE namespace ArssMenu - do not #include system headers here (they are in Tweak_UI_ESP).

// ------------------------------------------------------------
//  A) SETTINGS
// ------------------------------------------------------------
// true = เปิดโหมดข้อมูลจำลอง (demo) เป็นค่าเริ่มต้น  |  false = อ่านข้อมูลจริงจากเกม
inline constexpr bool kEspDemo = false;

struct EspCfg {
    // features
    bool  name = true, health = true, box = true, skeleton = false, weapon = false, distance = true;
    // tracking
    bool  line = false, arrow = true, viewDir = true, behindWall = true, count = true, radar = true;
    // style
    int   boxStyle = 1, color = 0, linePos = 0, healthSide = 0;     // box: 0 full 1 corner 2 round / side: 0 left 1 right
    float thick = 1.3f, opacity = 0.92f, cornerLen = 0.28f, skelAlpha = 0.8f;
    bool  shadow = true;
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
};

#define ESP_CFG_KEY @"ArssEspCfg"
inline void EspSave(const EspCfg& e) {
    [[NSUserDefaults standardUserDefaults] setObject:[NSData dataWithBytes:&e length:sizeof(EspCfg)] forKey:ESP_CFG_KEY];
}
inline void EspLoad(EspCfg& e) {
    NSData* d = [[NSUserDefaults standardUserDefaults] dataForKey:ESP_CFG_KEY];
    if (d && d.length == sizeof(EspCfg)) memcpy(&e, d.bytes, sizeof(EspCfg));   // ขนาดไม่ตรง (แก้ struct) = ใช้ค่าเริ่มต้น
    e.demo = kEspDemo;                                                          // เริ่มเกมใหม่ทุกครั้ง = ใช้ค่า kEspDemo (กันค่า demo เก่าที่บันทึกไว้)
}
inline EspCfg& E() {
    static EspCfg e; static bool init = false;
    if (!init) { init = true; EspLoad(e); }
    return e;
}

// ชุดสำเร็จรูป: 0 เรียบง่าย / 1 สมดุล (ค่าเริ่มต้น) / 2 ครบ   (คงสีที่เลือกไว้)
inline void EspApplyPreset(EspCfg& e, int p) {
    EspCfg d; d.preset = p; d.color = e.color; d.demo = e.demo; d.dbgOn = e.dbgOn; d.dbgScreen = e.dbgScreen; d.readGame = e.readGame;
    if (p == 0) {
        d.name = false; d.distance = false; d.arrow = true; d.radar = false; d.count = false;
        d.boxStyle = 1; d.thick = 1.1f; d.labelMax = 4.f; d.opacity = 0.85f;
    } else if (p == 2) {
        d.skeleton = true; d.weapon = true; d.line = true;
        d.boxStyle = 0; d.labelMax = 12.f; d.opacity = 1.0f;
    }
    e = d;
}

inline void PageEsp(float avail) {
    EspCfg& e = E();
    const char* preItems[3]  = { Tr(O_P_MIN), Tr(O_P_BAL), Tr(O_P_FULL) };
    const char* boxItems[3]  = { Tr(O_FULL), Tr(O_CORNER), Tr(O_ROUND) };
    const char* colItems[5]  = { Tr(C_VIOLET), Tr(C_CYAN), Tr(C_MINT), Tr(C_ROSE), Tr(C_WHITE) };
    const char* lineItems[3] = { Tr(O_TOP), Tr(O_CENTER), Tr(O_BOTTOM) };
    const char* sideItems[2] = { Tr(O_LEFT), Tr(O_RIGHT) };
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

// ------------------------------------------------------------
//  B) GAME DATA SLOTS   [FILL]   Offset / Pointer / Class / Field / Method
// ------------------------------------------------------------
namespace GameData {

    // ตรวจกับ dump แล้ว (2026-12-13): RVA ของเมธอดทุกตัวในตาราง Off ตรงกับ dump และอยู่ในคลาสที่ถูกต้อง
    //   (PlayerEntity / EntityManager / UnityEngine.Camera), field offset ของ PlayerEntity/EntityBase/EntityManager ตรงทั้งหมด,
    //   PlayerEntity ไม่มีคลาสลูก (เทียบ class pointer เพื่อแยกผู้เล่นได้)
    // ยังพิสูจน์จาก dump ไม่ได้ (generic = offset 0 ใน dump) -> ตรวจตอนรันที่ SETTINGS > DEBUG:
    //   layout ของ Dictionary (เทียบ _count กับ EntityManager.Count), หน่วยของ RotateY, ชนิดพิกัดจาก get_PosX vs field
    // ที่มา: com.tencent.rmcn_dump.cs (ไฟล์เต็ม, Unity IL2CPP, 142 assemblies)
    // ใช้ได้กับ build ที่ dump เท่านั้น - ตัวเลขใน dump ไม่ได้ทดสอบ runtime
    // หมายเหตุ: dump header Base=0x113294000 (รายงานเก่า 0x116c00000) แต่ RVA ตรงกัน = base เปลี่ยนตามรอบรัน (ASLR)
    //           จึงต้องหา gBase ตอน runtime เสมอ ห้ามฝังค่าจาก dump
    inline bool kModuleFallbackMain = true;          // true = ถ้าไม่เจอโมดูลตามชื่อ ใช้ executable หลักแทน
    inline const char* kModule = "UnityFramework";   // [CHECK] ชื่อโมดูล il2cpp บนเครื่องคุณ (dump ไม่ได้ระบุ)

    // ---- หา base ของโมดูลอัตโนมัติทุกครั้งที่เปิดเกม (dyld) ----
    // ค่า = ที่อยู่ที่โมดูลถูกโหลดใน process นี้ (เปลี่ยนทุกรอบเพราะ ASLR) -> คำนวณใหม่ทุกครั้งที่ process เริ่ม
    inline char g_baseImage[200] = "";               // path ของโมดูลที่ใช้เป็น base (ไว้ดูใน DEBUG)
    inline uintptr_t FindModuleBase(const char* name) {
        uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char* path = _dyld_get_image_name(i);
            if (path && strstr(path, name)) { strlcpy(g_baseImage, path, sizeof(g_baseImage)); return (uintptr_t)_dyld_get_image_header(i); }
        }
        return 0;
    }
    // คืน base (cache ไว้) ถ้าโมดูลยังโหลดไม่เสร็จจะคืน 0 แล้วลองใหม่รอบถัดไปเอง
    inline uintptr_t Base() {
        static uintptr_t b = 0;
        if (b) return b;
        b = FindModuleBase(kModule);
        if (!b && _dyld_image_count() > 0)            // เผื่อ il2cpp อยู่ใน executable หลัก
            if (kModuleFallbackMain) {
                b = (uintptr_t)_dyld_get_image_header(0);
                const char* nm = _dyld_get_image_name(0);
                snprintf(g_baseImage, sizeof(g_baseImage), "%s  (fallback: main executable)", nm ? nm : "?");
            }
        return b;
    }
    // ที่อยู่จริงของ RVA  ->  Base() + rva   (คืน 0 ถ้ายังหา base ไม่ได้ ให้เช็คก่อนใช้)
    inline uintptr_t A(uintptr_t rva) { uintptr_t b = Base(); return b ? b + rva : 0; }

    struct Off {
        // ===== 1) จุดเริ่มต้น (static)  =====================================
        // static field = offset ภายใน static_fields ของ class (ไม่ใช่ใน object)
        // Mc  (WizardGames.Soc.SocClient.Manager.Mc)  L1466713   -- static manager หลักของฝั่ง client
        uintptr_t Mc_Entity        = 0x10;   // MgrEntity            L1466725
        uintptr_t Mc_MyPlayer      = 0x50;   // MgrMyPlayer          L1466733
        uintptr_t Mc_Go            = 0x58;   // MgrEntityGo          L1466734
        uintptr_t Mc_Camera        = 0x80;   // MgrCamera            L1466739
        uintptr_t Mc_AoiGrid       = 0x4C8;  // MgrAoiGrid           L1466876
        // EntityManager (WizardGames.Soc.Share.Framework)  L933191
        uintptr_t EM_Instance      = 0x0;    // static <Instance>k__BackingField   L933195
        uintptr_t M_EM_GetInstance = 0x4E3DB88;  // static get_Instance()          L933241
        uintptr_t M_EM_Count       = 0x4E3DC28;  // get_Count()                    L933244
        uintptr_t M_EM_GetEntity   = 0x4E3DCC0;  // GetEntity(Int64 id)            L933247
        // PlayerEntity statics
        uintptr_t P_MyPlayerStatic = 0x18;   // static <MyPlayerClient>            L994316
        uintptr_t M_MyPlayerClient = 0x59A1C18;  // static get_MyPlayerClient()    L997933

        // ===== 2) รายชื่อ entity  ==========================================
        uintptr_t EM_Entities      = 0x18;   // Dictionary<Int64,EntityBase>  (EntityManager)  L933196
        // MgrEntity : รายชื่อผู้เล่นแยกไว้แล้ว  L1170870
        uintptr_t ME_PlayerCollider= 0xB8;   // Dictionary<Int64,PlayerEntity>   L1170876
        uintptr_t ME_RoleId2Player = 0xC0;   // Dictionary<UInt64,PlayerEntity>  L1170877
        uintptr_t ME_MonsterCollider=0xC8;   // Dictionary<Int64,MonsterEntity>  L1170878
        // MgrEntityGo : entity -> GameObject wrapper  L1452557
        uintptr_t MG_EntityGos     = 0xD0;   // Dictionary<Int32,Dictionary<Int64,IEntityGo>>  L1452563 (key นอก = ชนิด entity)

        // Dictionary<K,V> / List<T> layout: dump แสดงเป็น 0x0 (generic) -> ใช้ layout มาตรฐาน IL2CPP 64-bit
        // [VERIFY] ไม่ได้มาจาก dump  ตรวจกับเกมจริงก่อนใช้
        uintptr_t D_Entries        = 0x18;   // Entry[] _entries
        uintptr_t D_Count          = 0x20;   // Int32 _count
        uintptr_t A_First          = 0x20;   // ข้อมูลตัวแรกใน array (หลัง header)
        uintptr_t D_EntrySize      = 0x18;   // Entry<Int64,ref>: hash(4) next(4) key(8) value(8)
        uintptr_t D_EntryKey       = 0x8;
        uintptr_t D_EntryValue     = 0x10;

        // ===== 3) EntityBase / PlayerEntity (field offset ใน object) =======
        // EntityBase  L932806
        uintptr_t E_EntityId       = 0x30;   // Int64
        uintptr_t E_IsManaged      = 0x38;   // Boolean
        uintptr_t E_Components     = 0x40;   // Dictionary<Int32,ComponentBase>
        uintptr_t E_LodLevel       = 0x48;   // Int32
        uintptr_t E_IsGoLoaded     = 0x4C;   // Boolean
        uintptr_t E_Mid            = 0x50;   // UInt64
        uintptr_t M_E_GetEntityId  = 0x4E33474;  // get_EntityId()                 L932878
        // PlayerEntity : EntityBase  L994293+
        uintptr_t P_IsLocalPlayer  = 0x2E0;  // Boolean <bLocalPlayer>             L994434
        uintptr_t P_PosX_Smooth    = 0x5C;   // Single _PosX_Smooth                L994297
        uintptr_t P_PosY_Smooth    = 0x60;   // Single                             L994298
        uintptr_t P_PosZ_Smooth    = 0x64;   // Single                             L994299
        uintptr_t P_RotY_Smooth    = 0x94;   // Single <RotateY_Smooth>            L994306
        uintptr_t P_LastPosX       = 0x1B8;  // Single LastPosX/Y/Z                L994375
        uintptr_t P_LastPosY       = 0x1BC;
        uintptr_t P_LastPosZ       = 0x1C0;
        uintptr_t P_LastPlatformTf = 0x118;  // Transform LastPlatformTransform    L994333
        uintptr_t P_IsInAir        = 0x360;  // Boolean
        // (Hp/ชื่อ/ทีม ไม่มี field ตรง: เป็น property ผ่าน method ด้านล่าง)

        // ===== 4) GameObject / Transform / Bone  ===========================
        // BaseEntityGo  L1088087
        uintptr_t G_Entity         = 0x10;   // IEntity
        uintptr_t G_MainGo         = 0x18;   // GameObject
        uintptr_t G_MainTransform  = 0x20;   // Transform
        // BasePlayerGo : BaseEntityGo  L1089691
        uintptr_t G_PlayerEntity   = 0x68;   // PlayerEntity
        uintptr_t G_Animator       = 0x70;   // Animator
        uintptr_t G_RootBone       = 0x78;   // Transform
        // ClientPlayerGo : BasePlayerGo  L1091936
        uintptr_t G_HeadBone       = 0xD0;   // Transform
        uintptr_t G_BodyBone       = 0xD8;   // Transform
        uintptr_t G_SpineBone      = 0xE0;   // Transform
        uintptr_t G_LeftFootBone   = 0xE8;   // Transform
        uintptr_t G_RightFootBone  = 0xF0;   // Transform
        uintptr_t G_Neck           = 0xF8;   // Transform (Bip01Neck)
        uintptr_t G_ServerPlayer   = 0x100;  // PlayerEntity
        uintptr_t G_Bip01Head      = 0x1D8;  // Transform (private)
        // MgrCamera : MgrBase  L1074647
        uintptr_t C_Controller     = 0x18;   // CameraStateController
        uintptr_t C_BindGo         = 0x40;   // GameObject
        uintptr_t C_NewTransform   = 0x58;   // Transform
        uintptr_t C_InAds          = 0x60;   // Boolean

        // ===== 5) Method RVA (เทียบกับ gBase) ===============================
        // PlayerEntity
        uintptr_t M_PosX           = 0x5956C50;  // get_PosX          L995425
        uintptr_t M_PosY           = 0x5956DA4;  // get_PosY          L995431
        uintptr_t M_PosZ           = 0x5956EF8;  // get_PosZ          L995437
        uintptr_t M_PosX_Smooth    = 0x599C0C8;  // L997741
        uintptr_t M_PosY_Smooth    = 0x599C1FC;  // L997747
        uintptr_t M_PosZ_Smooth    = 0x599C330;  // L997753
        uintptr_t M_RotateY        = 0x5957170;  // get_RotateY (หน่วยมุมไม่ยืนยัน)  L995449
        uintptr_t M_RotateY_Smooth = 0x599C564;  // L997765
        uintptr_t M_Name           = 0x5962704;  // String            L996403
        uintptr_t M_TeamId         = 0x596CB70;  // Int64             L997261
        uintptr_t M_CampId         = 0x596CDA8;  // Int64             L997273
        uintptr_t M_RoleId         = 0x599B21C;  // UInt64            L1000099
        uintptr_t M_IsLocalPlayer  = 0x59B9F74;  // get_bLocalPlayer  L999253
        uintptr_t M_IsAlive        = 0x59C68CC;  // L1000120
        uintptr_t M_IsDead         = 0x59A90B0;  // L1000114
        uintptr_t M_IsWounded      = 0x59A9198;  // L1000108
        uintptr_t M_Hp             = 0x59C865C;  // Single            L1000150 (ความหมายจากชื่อ)
        uintptr_t M_MaxHp          = 0x59C8714;  // Single            L1000153
        uintptr_t M_PoseState      = 0x5958224;  // L995539
        uintptr_t M_WeaponId       = 0x59573B8;  // Int64             L995461
        uintptr_t M_WeaponTableId  = 0x59B2D54;  // Int64             L1000144
        uintptr_t M_WeaponType     = 0x59AAC48;  // Int32             L998446
        // MgrCamera
        uintptr_t M_SceneCamera    = 0x60B0F60;  // Camera            L1074691
        uintptr_t M_Forward2D      = 0x60B0D68;  // Vector2           L1074688
        // UnityEngine
        uintptr_t M_CamMain        = 0x8B9B9D0;  // static Camera.get_main()       L131222
        uintptr_t M_CamCurrent     = 0x8B9BA10;  // static Camera.get_current()    L131225
        uintptr_t M_W2S            = 0x8B9AB7C;  // Camera.WorldToScreenPoint(Vector3)
        uintptr_t M_W2S_Eye        = 0x8B9A77C;  // Camera.WorldToScreenPoint(Vector3, Eye)
        uintptr_t M_WorldToCam     = 0x8B99F5C;  // Camera.get_worldToCameraMatrix
        uintptr_t M_ProjMatrix     = 0x8B9A104;  // Camera.get_projectionMatrix
        uintptr_t M_PixelW         = 0x8B998CC;  // Camera.get_pixelWidth
        uintptr_t M_PixelH         = 0x8B9991C;  // Camera.get_pixelHeight
        uintptr_t M_ScreenW        = 0x8BB320C;  // static Screen.get_width
        uintptr_t M_ScreenH        = 0x8BB324C;  // static Screen.get_height
        uintptr_t M_TfGetPosition  = 0x8C45CD4;  // Transform.get_position         L153113
        uintptr_t M_TfLocalPos     = 0x8C441E0;  // Transform.get_localPosition
        uintptr_t M_TfChildCount   = 0x8C49C7C;
        uintptr_t M_TfGetChild     = 0x8C4A4B4;
        uintptr_t M_CompTransform  = 0x8C29790;  // Component.get_transform
        uintptr_t M_IsVisible      = 0x8BD7934;  // Renderer.get_isVisible
        uintptr_t M_GetBones       = 0x8BEDB54;  // SkinnedMeshRenderer.get_bones
        uintptr_t M_RootBone       = 0x8BED938;  // SkinnedMeshRenderer.get_rootBone

        // ===== ยังไม่มีใน dump (ต้องหาเอง / ตรวจ runtime) ====================
        // - TypeInfo / Il2CppClass address ของ class ใด ๆ (dump นี้ไม่มี script.json -> ใช้ get_Instance / ค้นจากเมธอดแทน)
        // - ชื่อ bone ของโมเดลตัวละครแบบเต็ม (มีแค่ Head/Body/Spine/Foot/Neck ใน ClientPlayerGo)
        // - View/Projection matrix ที่เป็น field (ใช้ M_W2S หรือ M_WorldToCam * M_ProjMatrix แทน)
        // - ความหมายของ Hp/RotateY: ยืนยันจากชื่อ method เท่านั้น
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
    char   name[24]   = "";
    char   weapon[20] = "";
    float  hp = 100.f, maxHp = 100.f;
    float  dist = 0.f;                   // เมตร
    bool   onScreen = true;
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

// ---- helper: อ่านหน่วยความจำอย่างปลอดภัย + เรียกเมธอดของเกม --------------------
struct EspV3 { float x, y, z; };

namespace EspMem {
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

    // Il2CppString: length(int32) ที่ +0x10, ตัวอักษร UTF-16 เริ่ม +0x14  -> UTF-8
    inline void Str(uintptr_t s, char* out, size_t cap) {
        out[0] = 0;
        if (!s || cap < 2) return;
        int len = Get<int>(s + 0x10, 0);
        if (len <= 0) return;
        if (len > 64) len = 64;
        uint16_t w[64];
        if (!Rd(s + 0x14, w, (size_t)len * 2)) return;
        size_t o = 0;
        for (int i = 0; i < len; i++) {
            uint32_t c = w[i];
            if (c >= 0xD800 && c <= 0xDBFF && i + 1 < len && w[i + 1] >= 0xDC00 && w[i + 1] <= 0xDFFF) {
                c = 0x10000 + ((c - 0xD800) << 10) + (w[i + 1] - 0xDC00); i++;
            }
            if (c < 0x80)       { if (o + 1 >= cap) break; out[o++] = (char)c; }
            else if (c < 0x800) { if (o + 2 >= cap) break; out[o++] = (char)(0xC0 | (c >> 6)); out[o++] = (char)(0x80 | (c & 0x3F)); }
            else if (c < 0x10000){ if (o + 3 >= cap) break; out[o++] = (char)(0xE0 | (c >> 12)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
            else                { if (o + 4 >= cap) break; out[o++] = (char)(0xF0 | (c >> 18)); out[o++] = (char)(0x80 | ((c >> 12) & 0x3F)); out[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); out[o++] = (char)(0x80 | (c & 0x3F)); }
        }
        out[o] = 0;
    }

    // ที่อยู่เมธอด (arm64e ต้อง sign pointer ก่อนเรียก)
    inline void* Fn(uintptr_t rva) {
        uintptr_t a = GameData::A(rva);
        if (!a) return nullptr;
#if defined(__has_feature)
#if __has_feature(ptrauth_calls)
        return ptrauth_sign_unauthenticated((void*)a, ptrauth_key_function_pointer, 0);
#endif
#endif
        return (void*)a;
    }
    // IL2CPP instance method: ret fn(this, MethodInfo*)
    template <class R> inline R CallThis(uintptr_t rva, uintptr_t self, R def = R()) {
        void* fn = Fn(rva);
        if (!fn || !self) return def;
        return ((R (*)(void*, const void*))fn)((void*)self, nullptr);
    }
    // IL2CPP static method: ret fn(MethodInfo*)
    template <class R> inline R CallStatic(uintptr_t rva, R def = R()) {
        void* fn = Fn(rva);
        if (!fn) return def;
        return ((R (*)(const void*))fn)(nullptr);
    }
    // Camera.WorldToScreenPoint(Vector3) : จุดเริ่ม (0,0) = มุมล่างซ้าย, z < 0 = อยู่หลังกล้อง
    inline EspV3 W2S(uintptr_t cam, EspV3 p) {
        void* fn = Fn(GameData::O().M_W2S);
        if (!fn || !cam) return EspV3{0, 0, -1};
        return ((EspV3 (*)(void*, EspV3, const void*))fn)((void*)cam, p, nullptr);
    }
}

// ============================================================
//  DEBUG  (เปิดดูได้ที่ SETTINGS > DEBUG)
//   - สถานะทุกขั้นของ EspFetch + ตัวนับ + ตรวจ layout ตอนรัน
//   - log ย้อนหลัง 48 บรรทัด / คัดลอกหรือบันทึกรายงานส่งต่อได้
//   - "รอยเท้า" (breadcrumb) เขียนลงไฟล์ mmap ทุกขั้น -> ถ้าเกม crash เปิดรอบหน้าจะเห็นว่าตายตรงไหน
// ============================================================
enum EspStage { ES_NOTRUN = 0, ES_OK, ES_NOBASE, ES_NOME, ES_NOCLASS, ES_NOCAM, ES_BADSCREEN, ES_NOPLAYERS, ES_FILTERED, ES_COUNT };
inline const char* EspStageName(int s) {
    static const char* n[ES_COUNT] = {
        "not run yet",
        "OK - reading game data",
        "no module base (check GameData::kModule)",
        "get_MyPlayerClient = null (no spawned player yet: still in lobby/loading - or wrong RVA)",
        "cannot read my object (bad pointer)",
        "Camera.main = null",
        "bad screen size from camera",
        "no other players found in EntityManager",
        "players found but none can be drawn" };
    return (s >= 0 && s < ES_COUNT) ? n[s] : "?";
}

struct EspDbg {
    int stage = ES_NOTRUN;
    long long frames = 0, okFrames = 0;
    uintptr_t me = 0, cls = 0, cam = 0, em = 0, dict = 0, entries = 0;
    int dictCount = -1, emCount = -1, pw = 0, ph = 0;
    int scanned = 0, cached = 0, drawn = 0;
    int sSkipClass = 0, sSkipHash = 0, sSkipNull = 0;                 // ผลสแกนล่าสุด
    int fStale = 0, fLocal = 0, fDead = 0, fZero = 0, fTeam = 0, fOff = 0;   // ผลเฟรมล่าสุด
    double fetchMs = 0, scanMs = 0, lastScanAt = 0;
    float myPos[3] = {0, 0, 0}, myYaw = 0, myHp = 0, myMaxHp = 0;
    float myPosFld[3] = {0, 0, 0};                                    // ตำแหน่งจาก field _PosX/Y/Z_Smooth (เทียบกับ getter)
    float yawRawMin = 1e9f, yawRawMax = -1e9f;                        // ช่วงค่า RotateY ดิบที่เคยเห็น (ไว้เดาหน่วย)
    long long myTeam = 0;
    char myName[24] = "";
    bool machOk = false;
    unsigned long textSize = 0;                                       // ขนาด __TEXT ของโมดูล (ไว้เช็คว่า RVA อยู่ในช่วงโค้ด)
    bool rvaIn[6] = {false, false, false, false, false, false};       // RVA อยู่ในช่วง __TEXT
    bool rvaOk[6] = {false, false, false, false, false, false};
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
inline constexpr float kEspHeadHeight = 1.75f;     // ความสูงจากเท้าถึงหัว (เมตร)  [VERIFY] ถ้ากรอบสูง/เตี้ยเกินให้ปรับ
inline constexpr bool  kEspYawRadians = false;     // true ถ้า RotateY เป็นเรเดียน  [VERIFY]
inline constexpr float kEspRescanSec  = 0.5f;      // สแกนรายชื่อผู้เล่นใหม่ทุกกี่วินาที

// รายชื่อผู้เล่น (cache) - สแกน EntityManager.Entities แล้วเก็บเฉพาะ object ที่ class เดียวกับผู้เล่นเรา
struct EspPlayerCache {
    enum { MAX = 64 };
    uintptr_t obj[MAX]; int64_t id[MAX]; int n = 0;
    double nextScan = 0;
};

inline void EspScanPlayers(EspPlayerCache& c, uintptr_t me, uintptr_t cls) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    EspDbg& d = D();
    double t0 = EspNowMs();
    c.n = 0; d.scanned = 0; d.sSkipClass = d.sSkipHash = d.sSkipNull = 0;
    d.em = d.dict = d.entries = 0; d.dictCount = d.emCount = -1;

    EspCrumb::Set("scan: call EntityManager.get_Instance");
    uintptr_t em = CallStatic<uintptr_t>(o.M_EM_GetInstance);
    d.em = em;
    EspCrumb::Set("scan: call EntityManager.get_Count");
    d.emCount = em ? CallThis<int>(o.M_EM_Count, em, -1) : -1;
    EspCrumb::Set("scan: read dictionary");
    uintptr_t dict = em ? Ptr(em + o.EM_Entities) : 0;
    d.dict = dict;
    uintptr_t entries = dict ? Ptr(dict + o.D_Entries) : 0;
    d.entries = entries;
    int count = dict ? Get<int>(dict + o.D_Count, -1) : -1;
    d.dictCount = count;

    // ตรวจ layout ของ Dictionary: _count (อ่านเอง) ควร >= Count ที่เกมรายงาน (ต่างได้นิดหน่อยเพราะช่องที่ถูกลบ)
    int mism = (count >= 0 && d.emCount >= 0 && (count < d.emCount || count > d.emCount + 64 + d.emCount / 4)) ? 1 : 0;
    if (mism != d.lastLoggedMismatch) {
        d.lastLoggedMismatch = mism;
        if (mism) EspLog("WARN dict layout? _count=%d but EntityManager.Count=%d -> check D_Entries/D_Count/EM_Entities", count, d.emCount);
        else      EspLog("dict layout OK: _count=%d, EntityManager.Count=%d", count, d.emCount);
    }

    if (dict && entries && count > 0) {
        if (count > 8192) count = 8192;
        static uint8_t buf[8192 * 0x18];                            // อ่าน entries ทั้งก้อนครั้งเดียว
        size_t es = o.D_EntrySize;
        if (Rd(entries + o.A_First, buf, (size_t)count * es)) {
            d.scanned = count;
            EspCrumb::Set("scan: filter entities by class");
            for (int i = 0; i < count && c.n < EspPlayerCache::MAX; i++) {
                const uint8_t* e = buf + (size_t)i * es;
                if (*(const int32_t*)e < 0) { d.sSkipHash++; continue; }     // ช่องว่าง (ถูกลบ)
                uintptr_t v = *(const uintptr_t*)(e + o.D_EntryValue);
                if (!v) { d.sSkipNull++; continue; }
                if (v == me) continue;
                if (Ptr(v) != cls) { d.sSkipClass++; continue; }             // ไม่ใช่ PlayerEntity
                c.obj[c.n] = v;
                c.id[c.n]  = *(const int64_t*)(e + o.D_EntryKey);
                c.n++;
            }
        } else EspLog("WARN cannot read entries array at 0x%lx (count=%d)", (unsigned long)(entries + o.A_First), count);
    }
    d.cached = c.n;
    d.scanMs = EspNowMs() - t0;
    d.lastScanAt = ImGui::GetTime();
    if (d.cached != d.lastLoggedCached) {
        d.lastLoggedCached = d.cached;
        EspLog("scan: entities=%d  other players=%d  (not player=%d, empty=%d)  %.2fms", d.scanned, d.cached, d.sSkipClass, d.sSkipHash + d.sSkipNull, d.scanMs);
    }
}

// ตรวจว่า RVA สำคัญอ่านได้จริง (ถ้าอ่านไม่ได้ = base ผิดโมดูล / dump คนละ build)
inline void EspSelfTestRva() {
    using namespace EspMem; GameData::Off& o = GameData::O();
    EspDbg& d = D();
    uintptr_t b = GameData::Base();
    // header ที่ dyld ให้มา map อยู่แน่นอน -> อ่านตรง ๆ ได้ (ไม่พึ่ง vm_read: หน้าโค้ดอาจอ่านผ่าน vm_read ไม่ได้ แต่เรียกใช้ได้ปกติ)
    d.machOk = b && *(volatile const uint32_t*)b == 0xFEEDFACFu;
    d.textSize = 0;
    if (d.machOk) { unsigned long sz = 0; if (getsegmentdata((const struct mach_header_64*)b, "__TEXT", &sz)) d.textSize = sz; }
    const uintptr_t rv[6] = { o.M_MyPlayerClient, o.M_EM_GetInstance, o.M_CamMain, o.M_W2S, o.M_PosX, o.M_Hp };
    for (int i = 0; i < 6; i++) {
        d.rvaIn[i] = d.textSize && rv[i] + 4 <= d.textSize;               // อยู่ในช่วงโค้ดของโมดูลหรือไม่
        uint32_t t; d.rvaOk[i] = b && Rd(GameData::A(rv[i]), &t, 4);     // อ่านได้ผ่าน vm/region (ข้อมูลเสริม)
    }
}

// [DONE]  อ่านข้อมูลเกม -> เติม EspFrame
//   me/EntityManager/Camera ผ่านเมธอด static (ไม่ต้องใช้ TypeInfo) -> W2S ด้วย Camera.WorldToScreenPoint
//   ต้องเรียกจากเธรดหลัก (drawInMTKView = main thread ตรงตามนี้อยู่แล้ว)
inline bool EspFetch(EspFrame& f) {
    using namespace EspMem; GameData::Off& o = GameData::O();
    EspDbg& d = D();
    EspCrumb::Init();
    struct Idle { ~Idle() { EspCrumb::Set("idle"); } } idleGuard;     // ออกจากฟังก์ชันปกติ = "idle"
    f.count = 0; d.frames++; d.drawn = 0;
    d.fStale = d.fLocal = d.fDead = d.fZero = d.fTeam = d.fOff = 0;
    const bool dbg = E().dbgOn;
    const double t0 = dbg ? EspNowMs() : 0.0;
    auto fail = [&](int st) -> bool { EspSetStage(st); if (dbg) d.fetchMs = EspNowMs() - t0; return false; };

    EspCrumb::Set("module base");
    if (!GameData::Base()) return fail(ES_NOBASE);

    EspCrumb::Set("call get_MyPlayerClient");
    uintptr_t me = CallStatic<uintptr_t>(o.M_MyPlayerClient);
    d.me = me;
    if (!me) return fail(ES_NOME);
    EspCrumb::Set("read my class pointer", -1, me);
    uintptr_t cls = Ptr(me);
    d.cls = cls;
    if (!cls) return fail(ES_NOCLASS);

    EspCrumb::Set("call Camera.get_main");
    uintptr_t cam = CallStatic<uintptr_t>(o.M_CamMain);
    d.cam = cam;
    if (!cam) return fail(ES_NOCAM);
    EspCrumb::Set("call Camera.pixelWidth/Height", -1, cam);
    int pw = CallThis<int>(o.M_PixelW, cam, 0), ph = CallThis<int>(o.M_PixelH, cam, 0);
    d.pw = pw; d.ph = ph;
    if (pw <= 0 || ph <= 0) return fail(ES_BADSCREEN);
    ImGuiIO& io = ImGui::GetIO();
    const float sx = io.DisplaySize.x / (float)pw, sy = io.DisplaySize.y / (float)ph;

    static EspPlayerCache cache;
    double now = ImGui::GetTime();
    bool scannedNow = false;
    if (now >= cache.nextScan) {
        EspSelfTestRva();
        EspScanPlayers(cache, me, cls);
        cache.nextScan = now + kEspRescanSec;
        scannedNow = true;
    }

    EspCrumb::Set("call my get_PosX/Y/Z/RotateY/TeamId", -1, me);
    EspV3 mp{ CallThis<float>(o.M_PosX, me), CallThis<float>(o.M_PosY, me), CallThis<float>(o.M_PosZ, me) };
    float myYaw = CallThis<float>(o.M_RotateY, me);
    if (myYaw < d.yawRawMin) d.yawRawMin = myYaw;
    if (myYaw > d.yawRawMax) d.yawRawMax = myYaw;
    if (kEspYawRadians) myYaw *= 57.29578f;
    const int64_t myTeam = CallThis<int64_t>(o.M_TeamId, me, 0);
    d.myPos[0] = mp.x; d.myPos[1] = mp.y; d.myPos[2] = mp.z; d.myYaw = myYaw; d.myTeam = (long long)myTeam;
    if (scannedNow) {                                                // ทดสอบอ่านตัวเรา: HP + ชื่อ (ใช้เช็ค layout ของ string)
        d.myPosFld[0] = Get<float>(me + o.P_PosX_Smooth, 0.f);
        d.myPosFld[1] = Get<float>(me + o.P_PosY_Smooth, 0.f);
        d.myPosFld[2] = Get<float>(me + o.P_PosZ_Smooth, 0.f);
        EspCrumb::Set("call my get_Hp/MaxHp/Name", -1, me);
        d.myHp = CallThis<float>(o.M_Hp, me, -1.f);
        d.myMaxHp = CallThis<float>(o.M_MaxHp, me, -1.f);
        Str(CallThis<uintptr_t>(o.M_Name, me, 0), d.myName, sizeof(d.myName));
        if (!d.myName[0]) EspLog("WARN my name is empty -> check M_Name / Il2CppString layout (+0x10 len, +0x14 chars)");
    }
    const float mr = myYaw * 0.01745329f, ms = sinf(mr), mc = cosf(mr);

    for (int i = 0; i < cache.n; i++) {
        uintptr_t p = cache.obj[i];
        EspCrumb::Set("player: validate", i, p);
        // ตรวจซ้ำก่อนเรียกเมธอด: ยังเป็น PlayerEntity เดิม (class + entityId ตรง)
        if (Ptr(p) != cls || Get<int64_t>(p + o.E_EntityId, -1) != cache.id[i]) {
            d.fStale++; cache.nextScan = 0;
            if (dbg && now >= d.nextStaleLog) { d.nextStaleLog = now + 2.0; EspLog("stale player #%d obj=0x%lx (class/id changed) -> rescan", i, (unsigned long)p); }
            continue;
        }
        if (Get<bool>(p + o.P_IsLocalPlayer, false)) { d.fLocal++; continue; }
        EspCrumb::Set("player: call get_IsAlive/IsDead", i, p);
        if (!CallThis<bool>(o.M_IsAlive, p, false) || CallThis<bool>(o.M_IsDead, p, false)) { d.fDead++; continue; }

        EspCrumb::Set("player: call get_PosX/Y/Z", i, p);
        EspV3 pos{ CallThis<float>(o.M_PosX, p), CallThis<float>(o.M_PosY, p), CallThis<float>(o.M_PosZ, p) };
        if (pos.x == 0.f && pos.y == 0.f && pos.z == 0.f) { d.fZero++; continue; }   // ยังไม่ spawn / ไม่มีตำแหน่ง
        float dx = pos.x - mp.x, dy = pos.y - mp.y, dz = pos.z - mp.z;
        float dist = sqrtf(dx * dx + dy * dy + dz * dz);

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

        EspCrumb::Set("player: call Camera.WorldToScreenPoint", i, p);
        EspV3 sf = W2S(cam, pos);
        EspV3 sh = W2S(cam, EspV3{ pos.x, pos.y + kEspHeadHeight, pos.z });
        en->onScreen = (sf.z > 0.f && sh.z > 0.f && sf.x > -pw * 0.2f && sf.x < pw * 1.2f && sf.y > -ph * 0.2f && sf.y < ph * 1.2f);
        if (!en->onScreen) d.fOff++;
        en->feet = ImVec2(sf.x * sx, (ph - sf.y) * sy);          // Unity: y ขึ้นจากล่างจอ -> ImGui: y ลงจากบนจอ
        en->head = ImVec2(sh.x * sx, (ph - sh.y) * sy);
        en->hasBones = false;                                     // ใช้กระดูกจำลองจากกรอบ
        en->visible  = true;                                      // [TODO] ยังไม่มีข้อมูล occlusion ใน dump

        EspCrumb::Set("player: call get_Hp/MaxHp", i, p);
        en->hp    = CallThis<float>(o.M_Hp, p, 100.f);
        en->maxHp = CallThis<float>(o.M_MaxHp, p, 100.f);
        if (en->maxHp < 1.f) en->maxHp = 100.f;

        EspCrumb::Set("player: call get_Name", i, p);
        Str(CallThis<uintptr_t>(o.M_Name, p, 0), en->name, sizeof(en->name));
        EspCrumb::Set("player: call get_CurrentWeaponTableId", i, p);
        int64_t wid = CallThis<int64_t>(o.M_WeaponTableId, p, 0);
        if (wid > 0) snprintf(en->weapon, sizeof(en->weapon), "#%lld", (long long)wid);   // dump ไม่มีตารางชื่ออาวุธ -> แสดง id

        EspCrumb::Set("player: call get_TeamId/RotateY", i, p);
        int64_t team = CallThis<int64_t>(o.M_TeamId, p, 0);
        en->isTeam = (myTeam != 0 && team == myTeam);
        if (en->isTeam) d.fTeam++;

        // เรดาร์: (ขวา, หน้า) เทียบทิศที่เรากำลังหัน
        en->rel = ImVec2(dx * mc - dz * ms, dx * ms + dz * mc);
        float yaw = CallThis<float>(o.M_RotateY, p);
        if (kEspYawRadians) yaw *= 57.29578f;
        en->yaw = yaw - myYaw;
    }

    d.drawn = f.count;
    if (scannedNow && f.count > 0) {                                  // สรุปผู้เล่นตัวแรกไว้ดูใน DEBUG
        const EspEntity& e0 = f.ents[0];
        snprintf(d.firstEnt, sizeof(d.firstEnt), "\"%s\" hp %.0f/%.0f  %.0fm  screen(%.0f,%.0f)%s", e0.name, e0.hp, e0.maxHp, e0.dist, e0.feet.x, e0.feet.y, e0.onScreen ? "" : " off-screen");
        if (!e0.name[0]) EspLog("WARN player name empty -> check M_Name / Il2CppString layout");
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

inline std::string EspReport() {
    EspDbg& d = D(); EspCfg& e = E(); GameData::Off& o = GameData::O();
    std::string s;
    EspAp(s, "=== ESP debug report ===\n");
    EspAp(s, "uptime %.1fs  frames %lld  okFrames %lld\n", ImGui::GetTime(), d.frames, d.okFrames);
    EspAp(s, "stage: %s (%d)\n", EspStageName(d.stage), d.stage);
    EspAp(s, "demo=%d dbgOn=%d  kModule=%s fallbackMain=%d\n", (int)e.demo, (int)e.dbgOn, GameData::kModule, (int)GameData::kModuleFallbackMain);
    EspAp(s, "image: %s\n", GameData::g_baseImage[0] ? GameData::g_baseImage : "(none)");
    EspAp(s, "base 0x%lx  machMagic %s  __TEXT size 0x%lx\n", (unsigned long)GameData::Base(), d.machOk ? "OK" : "BAD", d.textSize);
    EspAp(s, "overlay Metal errors: %d  (last code %ld)\n", g_mtlErrN.load(), g_mtlErrCode.load());
    EspAp(s, "read: vm_read fail=%lld viaRegion=%lld lastKr=%d  (code pages may be unreadable by vm_read - that alone is NOT an error)\n", EspMem::g_rdFail, EspMem::g_rdViaRegion, EspMem::g_lastKr);
    static const char* rn[6] = { "get_MyPlayerClient", "EM.get_Instance", "Camera.get_main", "Camera.W2S", "get_PosX", "get_Hp" };
    const uintptr_t rv[6] = { o.M_MyPlayerClient, o.M_EM_GetInstance, o.M_CamMain, o.M_W2S, o.M_PosX, o.M_Hp };
    for (int i = 0; i < 6; i++) EspAp(s, "RVA %-20s 0x%lx inText=%s readable=%s\n", rn[i], (unsigned long)rv[i], d.rvaIn[i] ? "yes" : "NO", d.rvaOk[i] ? "yes" : "no");
    EspAp(s, "me 0x%lx  class 0x%lx  camera 0x%lx  screen %dx%d\n", (unsigned long)d.me, (unsigned long)d.cls, (unsigned long)d.cam, d.pw, d.ph);
    EspAp(s, "EntityManager 0x%lx  dict 0x%lx  entries 0x%lx\n", (unsigned long)d.em, (unsigned long)d.dict, (unsigned long)d.entries);
    EspAp(s, "dict _count=%d  EM.Count=%d\n", d.dictCount, d.emCount);
    EspAp(s, "layout: EM_Entities=0x%lx D_Entries=0x%lx D_Count=0x%lx A_First=0x%lx EntrySize=0x%lx key=0x%lx val=0x%lx\n",
          (unsigned long)o.EM_Entities, (unsigned long)o.D_Entries, (unsigned long)o.D_Count, (unsigned long)o.A_First,
          (unsigned long)o.D_EntrySize, (unsigned long)o.D_EntryKey, (unsigned long)o.D_EntryValue);
    EspAp(s, "scan: entities=%d players=%d notPlayer=%d empty=%d  %.2fms (last %.1fs ago)\n", d.scanned, d.cached, d.sSkipClass, d.sSkipHash + d.sSkipNull, d.scanMs, ImGui::GetTime() - d.lastScanAt);
    EspAp(s, "frame: drawn=%d stale=%d local=%d dead=%d zeroPos=%d team=%d offscreen=%d  fetch %.2fms\n", d.drawn, d.fStale, d.fLocal, d.fDead, d.fZero, d.fTeam, d.fOff, d.fetchMs);
    EspAp(s, "me: \"%s\" hp %.0f/%.0f team %lld pos(%.1f, %.1f, %.1f) yaw %.1f\n", d.myName, d.myHp, d.myMaxHp, d.myTeam, d.myPos[0], d.myPos[1], d.myPos[2], d.myYaw);
    EspAp(s, "my pos getter (%.1f, %.1f, %.1f)  field _Pos*_Smooth (%.1f, %.1f, %.1f)\n", d.myPos[0], d.myPos[1], d.myPos[2], d.myPosFld[0], d.myPosFld[1], d.myPosFld[2]);
    if (d.yawRawMax >= d.yawRawMin) EspAp(s, "RotateY raw range seen: %.2f .. %.2f  (kEspYawRadians=%d)  %s\n", d.yawRawMin, d.yawRawMax, (int)kEspYawRadians,
        (d.yawRawMax - d.yawRawMin > 1.f && d.yawRawMax < 6.4f && d.yawRawMin > -6.4f && !kEspYawRadians) ? "<== looks like RADIANS, set kEspYawRadians=true" : "");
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
    snprintf(l[1], 128, "players %d  drawn %d  entities %d  dict %d/%d", d.cached, d.drawn, d.scanned, d.dictCount, d.emCount);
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
    InfoRow("mach-o / RVA", (d.machOk && d.rvaIn[0] && d.rvaIn[1] && d.rvaIn[2] && d.rvaIn[3] && d.rvaIn[4] && d.rvaIn[5]) ? "OK" : "check", (d.machOk && d.rvaIn[0] && d.rvaIn[3]) ? kOK : warn);
    snprintf(b, sizeof(b), "0x%lx", (unsigned long)d.me);
    InfoRow("my player", b, d.me ? white : warn);
    snprintf(b, sizeof(b), "0x%lx  %dx%d", (unsigned long)d.cam, d.pw, d.ph);
    InfoRow("camera", b, d.cam ? white : warn);
    snprintf(b, sizeof(b), "%d / %d", d.dictCount, d.emCount);
    bool dictOk = d.dictCount >= 0 && d.emCount >= 0 && d.dictCount >= d.emCount && d.dictCount <= d.emCount + 64 + d.emCount / 4;
    InfoRow("dict _count / Count", b, dictOk ? kOK : warn);
    snprintf(b, sizeof(b), "%d  (of %d)", d.cached, d.scanned);
    InfoRow("players", b, white);
    snprintf(b, sizeof(b), "%d  dead %d  zero %d", d.drawn, d.fDead, d.fZero);
    InfoRow("drawn", b, white);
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
    bool ok = e.demo ? (EspDemo(f), true) : (e.readGame ? EspFetch(f) : false);
    g_espActive = ok && f.count > 0;
    if (e.dbgScreen) EspDbgOverlay();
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
        ImU32 col = EspCol(e.color, a);

        if (!en.onScreen) { if (e.arrow) EArrow(dl, en, col); continue; }

        float bh = en.feet.y - en.head.y;
        if (bh < U(6.f)) continue;
        float bw = bh * 0.5f;
        ImVec2 p0(en.feet.x - bw * 0.5f, en.head.y), p1(en.feet.x + bw * 0.5f, en.feet.y);

        if (e.line) {
            ImVec2 from(io.DisplaySize.x * 0.5f, e.linePos == 0 ? 0.f : (e.linePos == 1 ? io.DisplaySize.y * 0.5f : io.DisplaySize.y));
            ELine(dl, from, ImVec2(en.feet.x, p1.y), EspCol(e.color, a * 0.45f), th * 0.7f);
        }
        if (e.skeleton) {
            if (!en.hasBones) EspBonesFromBox(en);
            ESkeleton(dl, en, EspCol(e.color, a * e.skelAlpha), th);
        }
        if (e.box)    EBox(dl, p0, p1, col, th, e.boxStyle, e.cornerLen);
        if (e.health) EHealth(dl, p0, p1, en.hp / ImMax(en.maxHp, 1.f), a, e.healthSide);

        if (rank < labelBudget && bh >= U(34.f)) {     // บน = ชื่อ / ล่าง = อาวุธ - ระยะ
            ImU32 tc = IM_COL32(245, 245, 255, (int)(255 * a));
            if (e.name) ELabel(dl, ImVec2(en.feet.x, p0.y - U(3.f)), en.name, tc, a, true);
            char buf[48]; buf[0] = 0;
            if (e.weapon && e.distance)  snprintf(buf, sizeof(buf), "%s  -  %.0fm", en.weapon, en.dist);
            else if (e.weapon)           snprintf(buf, sizeof(buf), "%s", en.weapon);
            else if (e.distance)         snprintf(buf, sizeof(buf), "%.0fm", en.dist);
            ELabel(dl, ImVec2(en.feet.x, p1.y + U(3.f)), buf, IM_COL32(200, 200, 215, (int)(255 * a)), a, false);
        }
    }

    if (e.radar) ERadar(dl, f, e);
    if (e.count) {
        char buf[16]; snprintf(buf, sizeof(buf), "%d", shown);
        ELabel(dl, ImVec2(io.DisplaySize.x * 0.5f, countY), buf, EspCol(e.color, 1.f), 1.f, false);
    }
}
