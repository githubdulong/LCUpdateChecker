#pragma once
#import <Foundation/Foundation.h>
#import <Security/Security.h>
// 钥匙串全量备份：SideStore 账户/证书在通用密码（service=com.SideStore.SideStore，
// 含 appleIDPassword/signingCertificate p12 私钥/adiPb/importedCert_*）；
// LC guest 在 team.com.kdt.livecontainer.shared[.1..127] 组，alis=容器ID。
// 插件在 LC 宿主进程内，同 entitlement 组可枚举读出、恢复时写回（team 前缀重映射）。
// 四类都导：通用密码/网络密码/证书/密钥。SEP/生物识别绑定密钥不可导出，
// 计入失败数如实报告，绝不静默装全。keychain.json 是明文（含 Apple ID 密码
// 与证书私钥），备份完成提示必须警告保管，文件本身设 0600+数据保护类。
static NSString *LCUCTeamPrefix(void){
    // 探针项取 agrp 首段=team id；用后即删。删除只带身份字段——带 value/
    // accessible 的删除字典可能匹配不上，探针残留会被下次导出当真项带走。
    NSDictionary *ident=@{(id)kSecClass:(id)kSecClassGenericPassword,
        (id)kSecAttrService:@"LCUC.teamProbe",(id)kSecAttrAccount:@"probe"};
    NSMutableDictionary *add=[ident mutableCopy];
    add[(id)kSecValueData]=[@"x" dataUsingEncoding:NSUTF8StringEncoding];
    add[(id)kSecAttrAccessible]=(id)kSecAttrAccessibleAfterFirstUnlock;
    SecItemDelete((__bridge CFDictionaryRef)ident);
    NSString *team=nil;
    if(SecItemAdd((__bridge CFDictionaryRef)add,NULL)==errSecSuccess){
        NSMutableDictionary *q=[ident mutableCopy];
        q[(id)kSecReturnAttributes]=@YES; q[(id)kSecMatchLimit]=(id)kSecMatchLimitOne;
        CFTypeRef r=NULL;
        if(SecItemCopyMatching((__bridge CFDictionaryRef)q,&r)==errSecSuccess&&r){
            NSString *agrp=[(__bridge NSDictionary*)r objectForKey:(id)kSecAttrAccessGroup];
            team=[agrp componentsSeparatedByString:@"."].firstObject;
            CFRelease(r);
        }
        SecItemDelete((__bridge CFDictionaryRef)ident);
    }
    return team.length?team:nil;
}
static NSArray *LCUCKeychainGroups(NSString *team){
    NSMutableArray *g=[NSMutableArray arrayWithObject:NSNull.null]; // 默认组（LC/SideStore 本体）
    if(team){
        [g addObject:[NSString stringWithFormat:@"%@.com.kdt.livecontainer.shared",team]];
        for(int i=1;i<=127;i++)
            [g addObject:[NSString stringWithFormat:@"%@.com.kdt.livecontainer.shared.%d",team,i]];
    }
    return g;
}
// 身份字段：决定"是不是同一项"。label/description/comment 不是身份，
// 混进删除/更新查询会因标签不同匹配不上旧项，导致恢复报重复失败。
static NSArray *LCUCKeychainIdentityKeys(void){
    return @[(id)kSecAttrAccessGroup,(id)kSecAttrService,(id)kSecAttrAccount,
             (id)kSecAttrServer,(id)kSecAttrProtocol,(id)kSecAttrAuthenticationType,
             (id)kSecAttrPort,(id)kSecAttrPath,@"alis"];
}
static NSDictionary *LCUCKeychainExport(void){
    NSString *team=LCUCTeamPrefix();
    NSMutableArray *items=[NSMutableArray array];
    NSMutableSet *seen=[NSMutableSet set];
    NSUInteger failed=0;
    if(!team) failed++; // team 探不到=guest 128 组全漏，必须计失败不能装全
    NSArray *classes=@[(id)kSecClassGenericPassword,(id)kSecClassInternetPassword,
                       (id)kSecClassCertificate,(id)kSecClassKey];
    BOOL countedMissingEntitlement=NO;
    for(id group in LCUCKeychainGroups(team)){
        for(id cls in classes){
            BOOL isKey=[cls isEqual:(id)kSecClassKey];
            NSMutableDictionary *q=[NSMutableDictionary dictionaryWithDictionary:@{
                (id)kSecClass:cls,(id)kSecMatchLimit:(id)kSecMatchLimitAll,
                (id)kSecReturnAttributes:@YES}];
            // 密钥类先只查属性：整组带 returnData 时只要有一把 SEP 密钥不可
            // 导出，整组查询就可能失败，把同组可导出的也拖没。逐项再取数据。
            if(!isKey) q[(id)kSecReturnData]=@YES;
            if([cls isEqual:(id)kSecClassGenericPassword]||[cls isEqual:(id)kSecClassInternetPassword])
                q[(id)kSecAttrSynchronizable]=(id)kSecAttrSynchronizableAny;
            if(group!=NSNull.null)q[(id)kSecAttrAccessGroup]=group;
            CFTypeRef r=NULL;
            OSStatus st=SecItemCopyMatching((__bridge CFDictionaryRef)q,&r);
            if(st==errSecMissingEntitlement&&group==NSNull.null&&!countedMissingEntitlement){
                countedMissingEntitlement=YES; failed++; // 默认组无权限=整组漏导，必须计失败
            }
            if(st==errSecItemNotFound||st==errSecMissingEntitlement){ if(r)CFRelease(r); continue; }
            if(st!=errSecSuccess||!r){ failed++; if(r)CFRelease(r); continue; }
            for(NSDictionary *it in (__bridge NSArray*)r){
                if([it[(id)kSecAttrService] isEqual:@"LCUC.teamProbe"]) continue; // 探针残留不入备份
                NSMutableDictionary *o=[NSMutableDictionary dictionary];
                o[@"class"]=cls;
                // 只收 JSON 安全类型：属性里混有 NSData/NSDate（证书序列号等）
                // 时整份 keychain.json 序列化会变 nil，备份静默丢钥匙串。
                for(NSString *k in @[(id)kSecAttrAccessGroup,(id)kSecAttrService,(id)kSecAttrAccount,
                                     (id)kSecAttrLabel,(id)kSecAttrDescription,(id)kSecAttrComment,
                                     (id)kSecAttrServer,(id)kSecAttrProtocol,(id)kSecAttrAuthenticationType,
                                     (id)kSecAttrPort,(id)kSecAttrPath,(id)kSecAttrAccessible,@"alis"])
                    if([it[k] isKindOfClass:NSString.class]||[it[k] isKindOfClass:NSNumber.class])
                        o[k]=it[k];
                o[@"sync"]=@([it[(id)kSecAttrSynchronizable] boolValue]);
                if([cls isEqual:(id)kSecClassCertificate]){
                    NSData *serial=it[(id)kSecAttrSerialNumber];
                    if([serial isKindOfClass:NSData.class])
                        o[@"serial"]=[serial base64EncodedStringWithOptions:0];
                }
                NSData *tag=isKey?it[(id)kSecAttrApplicationTag]:nil;
                if(isKey){
                    if([tag isKindOfClass:NSData.class])
                        o[@"tag"]=[tag base64EncodedStringWithOptions:0];
                    if([it[(id)kSecAttrKeyType] isKindOfClass:NSString.class])
                        o[@"keyType"]=it[(id)kSecAttrKeyType];
                    if([it[(id)kSecAttrKeyClass] isKindOfClass:NSString.class])
                        o[@"keyClass"]=it[(id)kSecAttrKeyClass];
                    if([it[(id)kSecAttrKeySizeInBits] isKindOfClass:NSNumber.class])
                        o[@"keySize"]=it[(id)kSecAttrKeySizeInBits];
                }
                // 去重键含全部身份字段：网络密码同 server+account 不同端口/协议
                // 是不同项，旧版去重键太粗会静默吞掉后一项。
                NSMutableString *dedupe=[NSMutableString stringWithFormat:@"%@|%@|%@",
                    cls,o[(id)kSecAttrAccessGroup]?:@"",o[@"sync"]];
                for(NSString *k in LCUCKeychainIdentityKeys())
                    [dedupe appendFormat:@"|%@",o[k]?:@""];
                [dedupe appendFormat:@"|%@|%@|%@",o[@"serial"]?:@"",o[@"tag"]?:@"",o[@"keyClass"]?:@""];
                if([seen containsObject:dedupe])continue;
                [seen addObject:dedupe];
                NSData *data=it[(id)kSecValueData];
                if(isKey){
                    NSMutableDictionary *dq=[NSMutableDictionary dictionary];
                    dq[(id)kSecClass]=cls; dq[(id)kSecReturnData]=@YES;
                    dq[(id)kSecMatchLimit]=(id)kSecMatchLimitOne;
                    if(o[(id)kSecAttrAccessGroup])dq[(id)kSecAttrAccessGroup]=o[(id)kSecAttrAccessGroup];
                    if(o[(id)kSecAttrLabel])dq[(id)kSecAttrLabel]=o[(id)kSecAttrLabel];
                    if(o[@"alis"])dq[@"alis"]=o[@"alis"];
                    if([tag isKindOfClass:NSData.class])dq[(id)kSecAttrApplicationTag]=tag;
                    CFTypeRef dr=NULL;
                    OSStatus dst=SecItemCopyMatching((__bridge CFDictionaryRef)dq,&dr);
                    if(dst==errSecSuccess&&[(__bridge id)dr isKindOfClass:NSData.class])
                        data=(__bridge NSData*)dr;
                    else { failed++; if(dr)CFRelease(dr); continue; } // SEP/不可导出，如实计数
                    o[@"data"]=[data base64EncodedStringWithOptions:0];
                    CFRelease(dr);
                }else{
                    if(![data isKindOfClass:NSData.class]){ failed++; continue; }
                    o[@"data"]=[data base64EncodedStringWithOptions:0];
                }
                [items addObject:o];
            }
            CFRelease(r);
        }
    }
    return @{@"format":@"lcuc-keychain-1",@"team":team?:@"",@"items":items,@"failed":@(failed)};
}
static NSString *LCUCRemapGroup(NSString *agrp,NSString *team){
    if(!agrp.length||!team.length)return agrp;
    NSRange dot=[agrp rangeOfString:@"."];
    if(dot.location==NSNotFound)return agrp;
    return [team stringByAppendingString:[agrp substringFromIndex:dot.location]];
}
// guest 组（.shared[.n]）退默认组等于没恢复（guest 看不见），不许假装成功；
// SideStore/LC 本体组不可用时退默认组至少把数据保住，但单独计数报告。
static BOOL LCUCKeychainGroupIsGuest(NSString *agrp){
    return [agrp containsString:@".com.kdt.livecontainer.shared"];
}
static NSDictionary *LCUCKeychainImport(NSDictionary *dump){
    NSString *team=LCUCTeamPrefix();
    NSUInteger ok=0,failed=0,fallback=0;
    for(NSDictionary *o in dump[@"items"]?:@[]){
        NSData *data=[[NSData alloc] initWithBase64EncodedString:o[@"data"]?:@"" options:0];
        if(!data){ failed++; continue; }
        NSString *cls=o[@"class"]?:(id)kSecClassGenericPassword;
        NSString *agrp=LCUCRemapGroup(o[(id)kSecAttrAccessGroup],team);
        if([cls isEqual:(id)kSecClassCertificate]){
            SecCertificateRef cert=SecCertificateCreateWithData(NULL,(__bridge CFDataRef)data);
            if(!cert){ failed++; continue; }
            NSMutableDictionary *item=[NSMutableDictionary dictionary];
            item[(id)kSecClass]=cls; item[(id)kSecValueRef]=(__bridge id)cert;
            if(o[(id)kSecAttrLabel])item[(id)kSecAttrLabel]=o[(id)kSecAttrLabel];
            if(agrp)item[(id)kSecAttrAccessGroup]=agrp;
            OSStatus st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
            if(st==errSecMissingEntitlement&&agrp&&!LCUCKeychainGroupIsGuest(agrp)){
                [item removeObjectForKey:(id)kSecAttrAccessGroup];
                st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
                if(st==errSecSuccess||st==errSecDuplicateItem)fallback++;
            }
            CFRelease(cert);
            if(st==errSecSuccess||st==errSecDuplicateItem)ok++; else failed++;
            continue;
        }
        if([cls isEqual:(id)kSecClassKey]){
            if(!o[@"keyType"]||!o[@"keyClass"]){ failed++; continue; }
            NSMutableDictionary *attrs=[NSMutableDictionary dictionary];
            attrs[(id)kSecAttrKeyType]=o[@"keyType"];
            attrs[(id)kSecAttrKeyClass]=o[@"keyClass"];
            if(o[@"keySize"])attrs[(id)kSecAttrKeySizeInBits]=o[@"keySize"];
            CFErrorRef err=NULL;
            SecKeyRef key=SecKeyCreateWithData((__bridge CFDataRef)data,
                                               (__bridge CFDictionaryRef)attrs,&err);
            if(err)CFRelease(err);
            if(!key){ failed++; continue; } // 新密钥没建出来前绝不动旧项
            NSData *tag=o[@"tag"]?[[NSData alloc] initWithBase64EncodedString:o[@"tag"] options:0]:nil;
            NSMutableDictionary *ident=[NSMutableDictionary dictionary];
            ident[(id)kSecClass]=cls;
            if(agrp)ident[(id)kSecAttrAccessGroup]=agrp;
            if(o[(id)kSecAttrLabel])ident[(id)kSecAttrLabel]=o[(id)kSecAttrLabel];
            if(o[@"alis"])ident[@"alis"]=o[@"alis"];
            if(tag)ident[(id)kSecAttrApplicationTag]=tag;
            NSMutableDictionary *item=[ident mutableCopy];
            item[(id)kSecValueRef]=(__bridge id)key;
            item[(id)kSecAttrAccessible]=o[(id)kSecAttrAccessible]?:(id)kSecAttrAccessibleAfterFirstUnlock;
            // 先加、重复则更新，更新不了才删后加：删后加失败旧密钥就没了
            OSStatus st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
            if(st==errSecDuplicateItem){
                st=SecItemUpdate((__bridge CFDictionaryRef)ident,
                    (__bridge CFDictionaryRef)@{(id)kSecValueRef:(__bridge id)key});
                if(st!=errSecSuccess){
                    SecItemDelete((__bridge CFDictionaryRef)ident);
                    st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
                }
            }
            if(st==errSecMissingEntitlement&&agrp&&!LCUCKeychainGroupIsGuest(agrp)){
                [item removeObjectForKey:(id)kSecAttrAccessGroup];
                [ident removeObjectForKey:(id)kSecAttrAccessGroup];
                st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
                if(st==errSecDuplicateItem)
                    st=SecItemUpdate((__bridge CFDictionaryRef)ident,
                        (__bridge CFDictionaryRef)@{(id)kSecValueRef:(__bridge id)key});
                if(st==errSecSuccess)fallback++;
            }
            CFRelease(key);
            if(st==errSecSuccess)ok++; else failed++;
            continue;
        }
        // 密码类：先加、重复则更新。旧版先删后加，加失败（accessible/sync
        // 不兼容等）时旧项已没了；先加后更新失败时旧项还在，可重试恢复。
        NSMutableDictionary *item=[NSMutableDictionary dictionary];
        item[(id)kSecClass]=cls;
        for(NSString *k in @[(id)kSecAttrService,(id)kSecAttrAccount,(id)kSecAttrLabel,
                             (id)kSecAttrDescription,(id)kSecAttrComment,(id)kSecAttrServer,
                             (id)kSecAttrProtocol,(id)kSecAttrAuthenticationType,
                             (id)kSecAttrPort,(id)kSecAttrPath,@"alis"])
            if(o[k])item[k]=o[k];
        if(agrp)item[(id)kSecAttrAccessGroup]=agrp;
        item[(id)kSecAttrSynchronizable]=[o[@"sync"] boolValue]?@YES:@NO;
        item[(id)kSecValueData]=data;
        item[(id)kSecAttrAccessible]=o[(id)kSecAttrAccessible]?:(id)kSecAttrAccessibleAfterFirstUnlock;
        OSStatus st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
        if(st==errSecDuplicateItem){
            NSMutableDictionary *ident=[NSMutableDictionary dictionary];
            ident[(id)kSecClass]=cls;
            for(NSString *k in LCUCKeychainIdentityKeys()) if(item[k])ident[k]=item[k];
            ident[(id)kSecAttrSynchronizable]=item[(id)kSecAttrSynchronizable];
            NSMutableDictionary *upd=[NSMutableDictionary dictionary];
            upd[(id)kSecValueData]=data;
            for(NSString *k in @[(id)kSecAttrLabel,(id)kSecAttrDescription,(id)kSecAttrComment])
                if(o[k])upd[k]=o[k];
            st=SecItemUpdate((__bridge CFDictionaryRef)ident,(__bridge CFDictionaryRef)upd);
            if(st!=errSecSuccess){ // 更新不了才删后加（备份里有数据，可重试）
                SecItemDelete((__bridge CFDictionaryRef)ident);
                st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
            }
        }
        if(st==errSecMissingEntitlement&&agrp&&!LCUCKeychainGroupIsGuest(agrp)){
            [item removeObjectForKey:(id)kSecAttrAccessGroup];
            st=SecItemAdd((__bridge CFDictionaryRef)item,NULL);
            if(st==errSecDuplicateItem){
                NSMutableDictionary *ident=[NSMutableDictionary dictionary];
                ident[(id)kSecClass]=cls;
                for(NSString *k in LCUCKeychainIdentityKeys())
                    if(item[k]&&![k isEqual:(id)kSecAttrAccessGroup])ident[k]=item[k];
                ident[(id)kSecAttrSynchronizable]=item[(id)kSecAttrSynchronizable];
                st=SecItemUpdate((__bridge CFDictionaryRef)ident,
                    (__bridge CFDictionaryRef)@{(id)kSecValueData:data});
            }
            if(st==errSecSuccess)fallback++;
        }
        if(st==errSecSuccess)ok++; else failed++;
    }
    return @{@"ok":@(ok),@"failed":@(failed),@"fallback":@(fallback)};
}
