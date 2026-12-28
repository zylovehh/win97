# BIZHIXIA2 新加密对接（build67 App 路，已与服务器格式对齐）

哥哥定：213 张全换新加密，名字 BIZHIXIA2，包名仍 .tendies，
钥匙不放 App、香港服务器按注册账号发，不加会员。
旧线关只留香港线，目录仓库转私有，过渡别锁死。解密本地做，不拖慢下载。

## 包格式（与服务器 reencrypt 脚本一致）
- 头 36 = "BIZHIXIA2"(9) + keyVersion u16 大端 + flags 1 + salt 16
  + 明文长度 u64 大端，整头作 AAD
- 其后 nonce 12 + AES-256-GCM 密文 + tag 16
- 每包钥匙 = HKDF-SHA256(主钥匙, salt, info="BIZHIXIA2-key-v2")
- 旧包 ZYLOVEv1/WALLIVE1 App 照常解（已下载旧包、本地导入不锁死）

## 服务器发的两样（按注册账号，已上线）
1. 令牌 token：登录/注册响应，App 带 Authorization: Bearer +
   X-Win97-Key（同一把）只发 hk 域名，UA Win97/67；401 换新重试一次。
2. 解密钥匙 decryptKey（hex 32 字节）+ keyVersion：登录/注册响应，
   或 POST /decrypt-key 带令牌拿。App 存钥匙串，退出登入清掉；
   没钥匙下到 BIZHIXIA2 包提示重新登录、不存包。

## App 行为
- 没登入：目录空提示注册/登录，拉不到包，解不开 BIZHIXIA2。
- 登入（注册用户或管理登入）：目录/包/封面/预览只走香港线，
  公开镜像不再兜底；管理登入用管理员账号密码向 /login 换令牌。
- 下载时不整包试解，只查钥匙在不在；解密在装包时本机做。
- 香港连不上：有缓存目录先看缓存；令牌过期自动换新重试。
