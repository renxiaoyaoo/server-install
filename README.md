# server-install

Standalone server notes and examples that are not part of the proxy-node
installer maintained on the `dev` branch.

## FRP

- `frp/frps.toml`: example FRP server configuration. Replace `CHANGE_ME`
  before use.
- `frp/nginx-conf/`: optional Nginx examples.
- `frp/frp-install.md`: setup notes.

## 现状（2026-12-02）

2026-12-02 核查：frp 运维参考文件仍自洽可用——frps.toml 语法解析通过，dashboard 端口 7500 与 nginx 示例（frps-dashboard 的 proxy_pass）一致，密码为 CHANGE_ME 占位符，与 README 和安装文档中“使用前改密码”的提示一致。安装文档提到的 frps.service 需在服务器上自建，仓内未附。
