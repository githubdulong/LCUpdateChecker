// LCUCDesign.h — 全插件统一设计规范（0.7.4 过夜版定版）
// 设置主页 / 宠物形象 / 下载主题三来源 / 预览页 共用同一套字号、行高、页眉、徽标、网格卡。
// 改排版只改这里，禁止各页面自创规格（旧版三套体系并存=排版乱的根源）。
#pragma once
#import <UIKit/UIKit.h>

// 字号细腻化（用户反馈文字又粗又深不精致）：整体降半档、字重降一档，
// 标题色不用纯 labelColor（深色下纯白发粗），用 92% 透明度柔化；副标题同理。
static inline UIFont *LCUCFontRowTitle(void){ return [UIFont systemFontOfSize:14]; }
static inline UIFont *LCUCFontRowDetail(void){ return [UIFont systemFontOfSize:13]; }
static inline UIFont *LCUCFontHeaderTitle(void){ return [UIFont systemFontOfSize:12 weight:UIFontWeightMedium]; }
static inline UIFont *LCUCFontHeaderDesc(void){ return [UIFont systemFontOfSize:12]; }
static inline UIFont *LCUCFontBadge(void){ return [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium]; }
static inline UIFont *LCUCFontGridName(void){ return [UIFont systemFontOfSize:11.5]; }
static inline UIFont *LCUCFontGridMeta(void){ return [UIFont systemFontOfSize:10]; }
static inline UIFont *LCUCFontPreviewName(void){ return [UIFont systemFontOfSize:16 weight:UIFontWeightMedium]; }
static inline UIFont *LCUCFontButton(void){ return [UIFont systemFontOfSize:14 weight:UIFontWeightMedium]; }
static inline UIFont *LCUCFontBody(void){ return [UIFont systemFontOfSize:13]; }
static inline UIFont *LCUCFontSegmented(void){ return [UIFont systemFontOfSize:12.5]; }
static inline UIFont *LCUCFontRowTitleMedium(void){ return [UIFont systemFontOfSize:14 weight:UIFontWeightMedium]; }
// 宠物形象页专用小一号（用户反馈文字太大）：标题 13.5 / 副标题 11
static inline UIFont *LCUCFontPetTitle(void){ return [UIFont systemFontOfSize:13]; }
static inline UIFont *LCUCFontPetDetail(void){ return [UIFont systemFontOfSize:11]; }
// 文字色：主文字 92%、副文字 secondary 90%，深浅色都柔和不发粗
static inline UIColor *LCUCColorRowTitle(void){ return [UIColor.labelColor colorWithAlphaComponent:0.92]; }
static inline UIColor *LCUCColorRowDetail(void){ return [UIColor.secondaryLabelColor colorWithAlphaComponent:0.9]; }

// 宠物页行内排版：标题与小字之间留 5pt，上下各留 10pt，不再紧挨着挤成一团
static inline void LCUCApplyPetRowLayout(UIListContentConfiguration *content, BOOL current){
    content.textToSecondaryTextVerticalPadding = 5;
    content.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(current?12:10, 16, current?12:10, 16);
    content.imageToTextPadding = 14;
}
// 行高：无图行 46 / 带 48 预览行 64 / 当前宠物行 88（72 预览，上下留白同普通行 8）
// 例外声明：授权正文 Body/横幅 Footnote 动态字号、红点胶囊、等宽 12、预览名 17/图 180 为有意例外
static const CGFloat LCUCRowHeightPlain = 46;
static const CGFloat LCUCRowHeightImage = 64;
static const CGFloat LCUCRowHeightCurrent = 88;
static const CGFloat LCUCPreviewSide = 48;
static const CGFloat LCUCPreviewSideCurrent = 72;
static const CGFloat LCUCRowHeightSubtitle = 58; // 双行副标题行（绑定页）
static const CGFloat LCUCStatusBarHeight = 28;
static const CGFloat LCUCRowHeightPet = 64;
static const CGFloat LCUCRowHeightPetCurrent = 84;
static const CGFloat LCUCPreviewSidePet = 40;
static const CGFloat LCUCPreviewSidePetCurrent = 60;

// 背景/卡片与 iOS 系统设置一致：浅色 #F2F2F7 页底 + 白卡，深色纯黑 #000000 页底 + #1C1C1E 卡片。
// 不用 systemGrouped/secondarySystemGrouped：插件页是 sheet 呈现，系统会给抬升色
// （深色页底变 #1C1C1E、卡片变 #2C2C2E），整页发灰不够黑。动态色只看明暗、不看抬升层级。
static inline UIColor *LCUCDynamicColor(CGFloat lr,CGFloat lg,CGFloat lb,CGFloat dr,CGFloat dg,CGFloat db){
    return [UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection *tc){
        return tc.userInterfaceStyle==UIUserInterfaceStyleDark
            ? [UIColor colorWithRed:dr green:dg blue:db alpha:1]
            : [UIColor colorWithRed:lr green:lg blue:lb alpha:1];
    }];
}
static inline UIColor *LCUCGroupedBackground(void){
    return LCUCDynamicColor(0xF2/255.0,0xF2/255.0,0xF7/255.0, 0,0,0);
}
static inline UIColor *LCUCCardBackground(void){
    return LCUCDynamicColor(1,1,1, 0x1C/255.0,0x1C/255.0,0x1E/255.0);
}
// 非分组页（下载/诊断）：浅色白、深色纯黑，同系统 systemBackground 基础层级
static inline UIColor *LCUCPageBackground(void){
    return LCUCDynamicColor(1,1,1, 0,0,0);
}
static inline void LCUCStyleTable(UITableView *t){
    t.backgroundColor = LCUCGroupedBackground();
    // separatorColor 本身就是系统发丝线色（浅色 alpha≈0.29）；再 colorWithAlphaComponent:0.7
    // 会把 alpha 抬到 0.7，线变得又深又粗（用户截图实锤）。直接用系统色。
    // 右边同样留 16，不贴卡片边（旧版 right=0，线顶到最右边）。
    t.separatorColor = UIColor.separatorColor;
    t.separatorInset = UIEdgeInsetsMake(0,16,0,16);
    if(@available(iOS 15.0,*)) t.sectionHeaderTopPadding = 0;
}

// 分组页眉：13 Medium 标题 + 12 说明，首组高 43、其余 52，卡片到下一标题空白 17
static inline UIView *LCUCSectionHeaderWithTopPadding(NSString *title, NSString *desc, CGFloat topPadding){
    UIView *v=[UIView new]; v.backgroundColor=UIColor.clearColor;
    UILabel *ti=[UILabel new]; ti.translatesAutoresizingMaskIntoConstraints=NO;
    ti.font=LCUCFontHeaderTitle(); ti.textColor=LCUCColorRowDetail(); ti.text=title;
    ti.numberOfLines=1; ti.lineBreakMode=NSLineBreakByTruncatingTail;
    UILabel *de=[UILabel new]; de.translatesAutoresizingMaskIntoConstraints=NO;
    de.font=LCUCFontHeaderDesc(); de.textColor=[UIColor.secondaryLabelColor colorWithAlphaComponent:0.75];
    de.numberOfLines=0; de.lineBreakMode=NSLineBreakByWordWrapping; de.text=desc; // 注释换行完整显示，不截断
    [v addSubview:ti]; [v addSubview:de];
    [NSLayoutConstraint activateConstraints:@[
        [ti.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:20],
        [ti.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-20],
        [ti.topAnchor constraintEqualToAnchor:v.topAnchor constant:topPadding],
        [ti.heightAnchor constraintEqualToConstant:16],
        [de.leadingAnchor constraintEqualToAnchor:ti.leadingAnchor],
        [de.trailingAnchor constraintEqualToAnchor:ti.trailingAnchor],
        [de.topAnchor constraintEqualToAnchor:ti.bottomAnchor constant:5],
        [de.bottomAnchor constraintEqualToAnchor:v.bottomAnchor constant:-7]]];
    return v;
}
static inline UIView *LCUCSectionHeader(NSString *title, NSString *desc, BOOL first){
    return LCUCSectionHeaderWithTopPadding(title,desc,first?6:15);
}
static inline CGFloat LCUCSectionHeaderHeight(BOOL first){ return first?49:58; }
// 注释多行时页眉增高：按可用宽度测 desc 行数，每多一行 +15
static inline CGFloat LCUCSectionHeaderHeightForDesc(NSString *desc, BOOL first, CGFloat width){
    CGFloat base=LCUCSectionHeaderHeight(first);
    if(!desc.length||width<=80)return base;
    CGRect r=[desc boundingRectWithSize:CGSizeMake(width-40,CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin
        attributes:@{NSFontAttributeName:LCUCFontHeaderDesc()} context:nil];
    NSInteger lines=MAX(1,(NSInteger)ceil(r.size.height/15.0));
    return base+(lines-1)*15;
}

// 状态徽标：下载蓝 / 已下载灰 / ✓ 使用中绿，三来源共用
typedef NS_ENUM(NSInteger, LCUCBadgeState){ LCUCBadgeDownload=0, LCUCBadgeDownloaded=1, LCUCBadgeUsing=2 };
static inline void LCUCApplyBadge(UIButton *badge, LCUCBadgeState state){
    badge.hidden=NO; badge.alpha=1; badge.enabled=YES;
    badge.titleLabel.font=LCUCFontBadge();
    [badge setTitleColor:UIColor.whiteColor forState:UIControlStateHighlighted];
    [badge setTitleColor:UIColor.whiteColor forState:UIControlStateDisabled];
    badge.layer.cornerRadius=10; badge.layer.cornerCurve=kCACornerCurveContinuous; badge.clipsToBounds=YES;
    badge.accessibilityTraits=UIAccessibilityTraitButton|(state==LCUCBadgeUsing?UIAccessibilityTraitSelected:0);
    switch(state){
        case LCUCBadgeUsing:
            badge.accessibilityLabel=LCUC_L(@"使用中");
            [badge setTitle:LCUC_L(@"✓ 使用中") forState:UIControlStateNormal];
            [badge setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            badge.backgroundColor=[UIColor.systemGreenColor colorWithAlphaComponent:0.88]; break;
        case LCUCBadgeDownloaded:
            badge.accessibilityLabel=LCUC_L(@"已下载，点按启用");
            [badge setTitle:LCUC_L(@"已下载") forState:UIControlStateNormal];
            [badge setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            badge.backgroundColor=[UIColor colorWithWhite:0.28 alpha:1]; // 灰黑底白字反色，看得清
            break;
        default:
            badge.accessibilityLabel=LCUC_L(@"下载");
            [badge setTitle:LCUC_L(@"下载") forState:UIControlStateNormal];
            [badge setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            badge.backgroundColor=[UIColor.systemBlueColor colorWithAlphaComponent:0.88]; break;
    }
}

// 网格卡（三来源共用）：3 列、间距 10、边距 12、格高=格宽+44、圆角 12
// 结构：徽标顶部居中 68×20 / 图（顶 34 给徽标让位）/ 名 11.5 1 行 / meta 10 1 行
static inline UICollectionViewFlowLayout *LCUCGridLayout(void){
    UICollectionViewFlowLayout *fl=[UICollectionViewFlowLayout new];
    fl.minimumInteritemSpacing=12; fl.minimumLineSpacing=12;
    fl.sectionInset=UIEdgeInsetsMake(14,16,14,16);
    return fl;
}
static inline CGSize LCUCGridItemSize(CGFloat width){
    CGFloat w=floor((width-32-24)/3.0);
    return CGSizeMake(w,w+42);
}
// 取/建网格卡子视图（tag 41 图 / 42 名 / 43 徽标 / 44 meta），只建一次复用
static inline void LCUCGridCellViews(UICollectionViewCell *c, UIImageView **ivOut,
                                     UILabel **nameOut, UIButton **badgeOut, UILabel **metaOut){
    UIImageView *iv=[c.contentView viewWithTag:41];
    UILabel *name=[c.contentView viewWithTag:42];
    UIButton *badge=[c.contentView viewWithTag:43];
    UILabel *meta=[c.contentView viewWithTag:44];
    c.layer.borderColor=UIColor.separatorColor.CGColor; // 动态色转 CGColor 会冻结，每次配置刷新（明暗切换不丢边框）
    if(!iv){
        c.backgroundColor=LCUCCardBackground();
        c.layer.cornerRadius=16; c.layer.cornerCurve=kCACornerCurveContinuous; c.clipsToBounds=YES;
        c.layer.borderWidth=0.5; c.layer.borderColor=UIColor.separatorColor.CGColor;
        iv=[UIImageView new]; iv.tag=41; iv.contentMode=UIViewContentModeScaleAspectFit;
        iv.clipsToBounds=YES; iv.translatesAutoresizingMaskIntoConstraints=NO;
        iv.layer.minificationFilter=kCAFilterTrilinear; iv.layer.magnificationFilter=kCAFilterLinear;
        iv.layer.contentsScale=UIScreen.mainScreen.scale; iv.opaque=NO;
        name=[UILabel new]; name.tag=42; name.font=LCUCFontGridName();
        name.textColor=LCUCColorRowTitle(); name.textAlignment=NSTextAlignmentCenter;
        name.numberOfLines=1; name.adjustsFontSizeToFitWidth=NO; name.lineBreakMode=NSLineBreakByTruncatingTail;
        name.translatesAutoresizingMaskIntoConstraints=NO;
        meta=[UILabel new]; meta.tag=44; meta.font=LCUCFontGridMeta();
        meta.textColor=[UIColor.tertiaryLabelColor colorWithAlphaComponent:0.9]; meta.textAlignment=NSTextAlignmentCenter;
        meta.numberOfLines=1; meta.lineBreakMode=NSLineBreakByTruncatingTail; meta.translatesAutoresizingMaskIntoConstraints=NO;
        badge=[UIButton buttonWithType:UIButtonTypeCustom]; badge.tag=43;
        badge.translatesAutoresizingMaskIntoConstraints=NO;
        badge.accessibilityLabel=LCUC_L(@"下载");
        [c.contentView addSubview:iv]; [c.contentView addSubview:name];
        [c.contentView addSubview:meta]; [c.contentView addSubview:badge];
        [NSLayoutConstraint activateConstraints:@[
            [badge.topAnchor constraintEqualToAnchor:c.contentView.topAnchor constant:8],
            [badge.centerXAnchor constraintEqualToAnchor:c.contentView.centerXAnchor],
            [badge.widthAnchor constraintEqualToConstant:68],
            [badge.heightAnchor constraintEqualToConstant:20],
            [iv.leadingAnchor constraintEqualToAnchor:c.contentView.leadingAnchor constant:14],
            [iv.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-14],
            [iv.topAnchor constraintEqualToAnchor:c.contentView.topAnchor constant:34],
            [iv.bottomAnchor constraintEqualToAnchor:name.topAnchor constant:-4],
            [name.leadingAnchor constraintEqualToAnchor:c.contentView.leadingAnchor constant:6],
            [name.trailingAnchor constraintEqualToAnchor:c.contentView.trailingAnchor constant:-6],
            [name.heightAnchor constraintEqualToConstant:15],
            [name.bottomAnchor constraintEqualToAnchor:meta.topAnchor constant:-1],
            [meta.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
            [meta.trailingAnchor constraintEqualToAnchor:name.trailingAnchor],
            [meta.heightAnchor constraintEqualToConstant:13],
            [meta.bottomAnchor constraintEqualToAnchor:c.contentView.bottomAnchor constant:-7]]];
    }
    if(ivOut)*ivOut=iv; if(nameOut)*nameOut=name;
    if(badgeOut)*badgeOut=badge; if(metaOut)*metaOut=meta;
}

// 底部状态条（三来源共用）：高 32、12pt、不自适应缩放
static inline UILabel *LCUCStatusBar(void){
    UILabel *l=[UILabel new]; l.translatesAutoresizingMaskIntoConstraints=NO;
    l.font=[UIFont systemFontOfSize:11]; l.textColor=[UIColor.tertiaryLabelColor colorWithAlphaComponent:0.9];
    l.textAlignment=NSTextAlignmentCenter; l.numberOfLines=1;
    l.backgroundColor=UIColor.clearColor;
    return l;
}
