// ============================================================
//  EspCore.h  v2  -  ESP settings + overlay renderer + game-data slots
//
//  ติดตั้งแล้วในไฟล์ Tweak_UI_ESP (include ภายใน namespace ArssMenu, ก่อน DrawPill)
//    - ข้อความเมนู (MENU_STRINGS) เพิ่มแล้ว
//    - Draw() เรียก  DrawEsp(top)  และ  if (g_espActive) g_fast = true  แล้ว
//
//  ส่วนที่ต้องใส่เอง:  EspFetch()  (หัวข้อ C)   ตาราง offset/RVA อยู่หัวข้อ B
//  สวิตช์ "Preview (demo)" ในแท็บ ESP = ข้อมูลจำลองไว้ดูหน้าตา (ปกติปิด จอจะเหมือนเดิม)
//  การตั้งค่าบันทึกอัตโนมัติ (NSUserDefaults)
// ============================================================
#pragma once
// NOTE: included INSIDE namespace ArssMenu - do not #include system headers here (they are in Tweak_UI_ESP).

// ------------------------------------------------------------
//  A) SETTINGS
// ------------------------------------------------------------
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
    bool  demo = false;                                              // true = ตัวอย่างจำลอง (ปกติปิด)
    int   preset = 1;
};

#define ESP_CFG_KEY @"ArssEspCfg"
inline void EspSave(const EspCfg& e) {
    [[NSUserDefaults standardUserDefaults] setObject:[NSData dataWithBytes:&e length:sizeof(EspCfg)] forKey:ESP_CFG_KEY];
}
inline void EspLoad(EspCfg& e) {
    NSData* d = [[NSUserDefaults standardUserDefaults] dataForKey:ESP_CFG_KEY];
    if (d && d.length == sizeof(EspCfg)) memcpy(&e, d.bytes, sizeof(EspCfg));   // ขนาดไม่ตรง (แก้ struct) = ใช้ค่าเริ่มต้น
}
inline EspCfg& E() {
    static EspCfg e; static bool init = false;
    if (!init) { init = true; EspLoad(e); }
    return e;
}

// ชุดสำเร็จรูป: 0 เรียบง่าย / 1 สมดุล (ค่าเริ่มต้น) / 2 ครบ   (คงสีที่เลือกไว้)
inline void EspApplyPreset(EspCfg& e, int p) {
    EspCfg d; d.preset = p; d.color = e.color; d.demo = e.demo;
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
            Check(Tr(E_DEMO), &e.demo);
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

    // ที่มา: com.tencent.rmcn_dump.cs (ไฟล์เต็ม, Unity IL2CPP, 142 assemblies)
    // ใช้ได้กับ build ที่ dump เท่านั้น - ตัวเลขใน dump ไม่ได้ทดสอบ runtime
    // หมายเหตุ: dump header Base=0x113294000 (รายงานเก่า 0x116c00000) แต่ RVA ตรงกัน = base เปลี่ยนตามรอบรัน (ASLR)
    //           จึงต้องหา gBase ตอน runtime เสมอ ห้ามฝังค่าจาก dump
    inline bool kModuleFallbackMain = true;          // true = ถ้าไม่เจอโมดูลตามชื่อ ใช้ executable หลักแทน
    inline const char* kModule = "UnityFramework";   // [CHECK] ชื่อโมดูล il2cpp บนเครื่องคุณ (dump ไม่ได้ระบุ)

    // ---- หา base ของโมดูลอัตโนมัติทุกครั้งที่เปิดเกม (dyld) ----
    // ค่า = ที่อยู่ที่โมดูลถูกโหลดใน process นี้ (เปลี่ยนทุกรอบเพราะ ASLR) -> คำนวณใหม่ทุกครั้งที่ process เริ่ม
    inline uintptr_t FindModuleBase(const char* name) {
        uint32_t n = _dyld_image_count();
        for (uint32_t i = 0; i < n; i++) {
            const char* path = _dyld_get_image_name(i);
            if (path && strstr(path, name)) return (uintptr_t)_dyld_get_image_header(i);
        }
        return 0;
    }
    // คืน base (cache ไว้) ถ้าโมดูลยังโหลดไม่เสร็จจะคืน 0 แล้วลองใหม่รอบถัดไปเอง
    inline uintptr_t Base() {
        static uintptr_t b = 0;
        if (b) return b;
        b = FindModuleBase(kModule);
        if (!b && _dyld_image_count() > 0)            // เผื่อ il2cpp อยู่ใน executable หลัก
            if (kModuleFallbackMain) b = (uintptr_t)_dyld_get_image_header(0);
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

// [FILL]  อ่านข้อมูลเกม -> เติม EspFrame (คืน false = เฟรมนี้ไม่มีข้อมูล)
//   ลำดับที่แนะนำ: base -> TypeInfo -> PlayerList -> วนผู้เล่น -> Field -> ตำแหน่งโลก
//                  -> WorldToScreen -> head/feet/bone/rel/yaw
inline bool EspFetch(EspFrame& f) {
    (void)f;
    // ---- ใส่โค้ดของคุณที่นี่ ----
    return false;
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
    bool ok = e.demo ? (EspDemo(f), true) : EspFetch(f);
    g_espActive = ok && f.count > 0;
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
