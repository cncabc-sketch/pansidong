#!/usr/bin/env bash
set -euo pipefail

APP_NAME="盘丝洞"
REPO="https://github.com/cncabc-sketch/pansidong"
RAW_BASE="https://raw.githubusercontent.com/cncabc-sketch/pansidong/main"
INSTALL_ROOT="${X_MILI_DOCKER_ROOT:-/opt/x-mili-docker}"
SRC_DIR="${X_MILI_DOCKER_SOURCE_DIR:-${INSTALL_ROOT}/src}"
DATA_DIR="${X_MILI_DOCKER_DATA_DIR:-/etc/x-ui}"
CERT_DIR="${X_MILI_DOCKER_CERT_DIR:-/root/cert}"
CONTAINER_NAME="${X_MILI_DOCKER_CONTAINER:-ml_app}"
IMAGE_NAME="${X_MILI_DOCKER_IMAGE:-x-mili:latest}"
HY2_DIR="/opt/hysteria-psd"
HY2_PORT="${X_MILI_HY2_PORT:-8444}"
HY2_SNI="www.yahoo.com"
hy2_password=""
hy2_installed=0
COMPOSE_FILE="${INSTALL_ROOT}/docker-compose.yml"
LANG_DIR="/etc/x-mili"
LANG_FILE="${LANG_DIR}/lang"

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

log() { echo -e "${green}[盘丝洞]${plain} $*"; }
warn() { echo -e "${yellow}[盘丝洞]${plain} $*"; }
fail() { echo -e "${red}[盘丝洞]${plain} $*" >&2; exit 1; }
step() { echo -e "${green}[盘丝洞]${plain} ${yellow}[$1/$2]${plain} $3"; }

[[ ${EUID} -ne 0 ]] && fail "请使用 root 运行 / Please run as root"

choose_language() {
    [[ -f "${LANG_FILE}" ]] && X_MILI_LANG=$(cat "${LANG_FILE}")
    if [[ -z "${X_MILI_LANG:-}" ]]; then
        echo -e "${green}1.${plain} English"
        echo -e "${green}2.${plain} 简体中文"
        read -rp "Please choose language / 请选择语言 [1-2]: " choice
        [[ "${choice}" == "2" ]] && X_MILI_LANG="zh_CN" || X_MILI_LANG="en_US"
        mkdir -p "${LANG_DIR}"
        echo "${X_MILI_LANG}" > "${LANG_FILE}"
    fi
}

is_zh() { [[ "${X_MILI_LANG}" == "zh_CN" ]]; }

install_base_deps() {
    if command -v apt-get >/dev/null 2>&1; then
        apt-get -o DPkg::Lock::Timeout=1800 update
        apt-get -o DPkg::Lock::Timeout=1800 install -y ca-certificates curl git openssl
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y ca-certificates curl git openssl
    elif command -v yum >/dev/null 2>&1; then
        yum install -y ca-certificates curl git openssl
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache ca-certificates curl git
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm ca-certificates curl git
    elif command -v zypper >/dev/null 2>&1; then
        zypper refresh
        zypper -q install -y ca-certificates curl git
    else
        fail "Unsupported package manager / 不支持的包管理器"
    fi
}

install_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        is_zh && log "正在安装 Docker" || log "Installing Docker"
        curl -fsSL https://get.docker.com -o /tmp/x-mili-get-docker.sh
        sh /tmp/x-mili-get-docker.sh
    fi
    if command -v systemctl >/dev/null 2>&1; then
        systemctl enable --now docker >/dev/null 2>&1 || true
    elif command -v service >/dev/null 2>&1; then
        service docker start >/dev/null 2>&1 || true
    fi
    docker info >/dev/null 2>&1 || fail "Docker daemon is not running / Docker 服务未运行"
    docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin is missing / 缺少 docker compose 插件"
}

preflight_check() {
    local mem_mb disk_gb
    mem_mb=$(awk '/MemAvailable/ {print int($2/1024)}' /proc/meminfo 2>/dev/null || echo 0)
    disk_gb=$(df -Pk / 2>/dev/null | awk 'NR==2 {print int($4/1024/1024)}')
    if [[ "${mem_mb}" -gt 0 && "${mem_mb}" -lt 512 ]]; then
        warn "可用内存仅 ${mem_mb}MB，偏小：构建/运行可能吃紧，建议 1G 以上或加 swap"
    fi
    if [[ "${disk_gb}" -lt 3 ]]; then
        warn "根分区可用空间约 ${disk_gb}G，偏紧：Docker 构建需要预留空间，建议至少 3G"
    fi
    if [[ ! -c /dev/net/tun ]]; then
        warn "未检测到 /dev/net/tun：脚本会尝试创建；OpenVZ/LXC 机需先在服务商面板开启 TUN，否则 VPNGate 连不上"
    fi
}

prepare_tun() {
    mkdir -p /dev/net
    if [[ ! -c /dev/net/tun ]]; then
        mknod /dev/net/tun c 10 200
    fi
    chmod 600 /dev/net/tun
}

prepare_source() {
    mkdir -p "${INSTALL_ROOT}" "${DATA_DIR}" "${CERT_DIR}"
    if [[ -d "${SRC_DIR}/.git" ]]; then
        git -C "${SRC_DIR}" fetch --depth=1 origin main
        git -C "${SRC_DIR}" reset --hard origin/main
    else
        rm -rf "${SRC_DIR}"
        git clone --depth=1 "${REPO}" "${SRC_DIR}"
    fi
    chmod +x "${SRC_DIR}/DockerInit.sh" "${SRC_DIR}/DockerEntrypoint.sh" 2>/dev/null || true
}

write_compose() {
    cat > "${COMPOSE_FILE}" <<EOF
services:
  ml:
    build:
      context: ${SRC_DIR}
      dockerfile: Dockerfile
    image: ${IMAGE_NAME}
    container_name: ${CONTAINER_NAME}
    volumes:
      - ${DATA_DIR}:/etc/x-ui
      - ${CERT_DIR}:/root/cert
    environment:
      XRAY_VMESS_AEAD_FORCED: "false"
      XUI_ENABLE_FAIL2BAN: "false"
    tty: true
    # Xray/WARP/VPNGate need host networking and /dev/net/tun; this intentionally trades container isolation for VPN routing.
    network_mode: host
    cap_add:
      - NET_ADMIN
    devices:
      - /dev/net/tun:/dev/net/tun
    restart: unless-stopped
EOF
}

compose() {
    docker compose -f "${COMPOSE_FILE}" "$@"
}

exec_container() {
    if [[ -t 0 ]]; then
        docker exec -it "${CONTAINER_NAME}" "$@"
    else
        docker exec "${CONTAINER_NAME}" "$@"
    fi
}

gen_random_string() {
    local length="$1"
    tr -dc 'a-zA-Z0-9' </dev/urandom | head -c "${length}"
}

normalize_web_path() {
    local path="$1"
    [[ -n "${path}" ]] || path="/"
    [[ "${path}" == /* ]] || path="/${path}"
    [[ "${path}" == */ ]] || path="${path}/"
    echo "${path}"
}

extract_setting() {
    local info="$1"
    local key="$2"
    echo "${info}" | awk -v k="${key}:" '$1 == k {print $2; exit}'
}

container_setting() {
    docker exec "${CONTAINER_NAME}" /app/x-ui setting "$@" 2>/dev/null || true
}

panel_needs_initialization() {
    local info
    info=$(container_setting -show true)
    [[ -z "${info}" ]] && return 0
    echo "${info}" | grep -q "hasDefaultCredential: true"
}

read_panel_port() {
    local current_port="${1:-2053}"
    while true; do
        if is_zh; then
            read -rp "请设置登录面板的端口 [默认 ${current_port}]: " panel_port
        else
            read -rp "Panel port [default ${current_port}]: " panel_port
        fi
        panel_port="${panel_port:-$current_port}"
        if [[ "${panel_port}" =~ ^[0-9]+$ ]] && ((panel_port >= 1 && panel_port <= 65535)); then
            return
        fi
        is_zh && warn "端口必须是 1-65535" || warn "Port must be 1-65535"
    done
}

init_panel_settings() {
    panel_credentials_initialized=0
    if ! panel_needs_initialization; then
        is_zh && log "检测到已有非默认面板账号，保留现有登录信息" || log "Existing non-default panel account detected, keeping current login"
        return
    fi

    local info current_port
    info=$(container_setting -show true)
    current_port=$(extract_setting "${info}" "port")
    current_port="${current_port:-2053}"

    panel_username="${X_MILI_USERNAME:-}"
    panel_password="${X_MILI_PASSWORD:-}"
    panel_web_path="${X_MILI_WEB_BASE_PATH:-}"
    panel_port="${X_MILI_PANEL_PORT:-}"

    if [[ -t 0 ]]; then
        echo ""
        if is_zh; then
            echo -e "${green}Docker 首次安装向导：直接回车将随机生成，更安全。${plain}"
            read -rp "请设置登录面板的账号 [随机]: " panel_username
            read -rp "请设置登录面板的密码 [随机]: " panel_password
            [[ -n "${X_MILI_PANEL_PORT:-}" ]] || read_panel_port "${current_port}"
            read -rp "请设置登录面板的安全后缀 [随机，例如 /$(gen_random_string 8)/]: " panel_web_path
        else
            echo -e "${green}Docker first-time setup: press Enter to generate secure random values.${plain}"
            read -rp "Panel username [random]: " panel_username
            read -rp "Panel password [random]: " panel_password
            [[ -n "${X_MILI_PANEL_PORT:-}" ]] || read_panel_port "${current_port}"
            read -rp "Panel secure URL suffix [random, e.g. /$(gen_random_string 8)/]: " panel_web_path
        fi
    fi

    panel_username="${panel_username:-$(gen_random_string 10)}"
    panel_password="${panel_password:-$(gen_random_string 18)}"
    panel_web_path="${panel_web_path:-$(gen_random_string 18)}"
    panel_web_path=$(normalize_web_path "${panel_web_path}")
    panel_port="${panel_port:-$current_port}"

    docker exec "${CONTAINER_NAME}" /app/x-ui setting \
        -username "${panel_username}" \
        -password "${panel_password}" \
        -port "${panel_port}" \
        -resetTwoFactor true >/dev/null
    docker exec "${CONTAINER_NAME}" /app/x-ui setting -webBasePath "${panel_web_path}" >/dev/null
    docker restart "${CONTAINER_NAME}" >/dev/null
    panel_credentials_initialized=1
}

get_server_ip() {
    local ip
    ip=$(curl -s --max-time 3 https://api.ipify.org || true)
    [[ -n "${ip}" ]] || ip=$(curl -s --max-time 3 https://4.ident.me || true)
    [[ -n "${ip}" ]] && echo "${ip}" || echo "服务器IP"
}

# 独立 HY2 高速服务：面板内置 hysteria 入站与 Clash/mihomo 不互通，改走
# 官方 hysteria 二进制旁挂。出站写死本地 socks 11080（面板 Mixed 入站），
# 流量进 VPNGate 隧道，与普通节点共用出口；面板里挑哪个节点，它跟着走。
# 参数文件写进证书目录（${CERT_DIR}/hy2.json，容器里挂为 /root/cert），
# 面板 Clash 订阅导出读到它就自动带上 HY2 节点。
# 本函数任何一步失败只警告不中断：HY2 是加速项，装不上不影响面板使用。
install_hy2() {
    hy2_installed=0
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "无 systemd，跳过 HY2 高速服务安装（不影响面板使用）"
        return 0
    fi
    if ! command -v openssl >/dev/null 2>&1; then
        warn "缺少 openssl，跳过 HY2 高速服务安装（不影响面板使用）"
        return 0
    fi
    local asset
    case "$(uname -m)" in
        x86_64 | amd64) asset="hysteria-linux-amd64" ;;
        aarch64 | arm64) asset="hysteria-linux-arm64" ;;
        armv7l | armv7*) asset="hysteria-linux-armv7" ;;
        *) warn "架构 $(uname -m) 暂无 HY2 官方二进制，跳过 HY2 安装"; return 0 ;;
    esac
    mkdir -p "${HY2_DIR}" "${CERT_DIR}"
    # 密码复用顺序：参数文件 → 已有服务配置 → 新随机。重装/更新不换密码，
    # 已导入订阅的客户端不会集体失效。
    hy2_password=""
    if [[ -f "${CERT_DIR}/hy2.json" ]]; then
        hy2_password=$(sed -n 's/.*"password"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "${CERT_DIR}/hy2.json" | head -1)
    fi
    if [[ -z "${hy2_password}" && -f "${HY2_DIR}/config.yaml" ]]; then
        hy2_password=$(awk '/^[[:space:]]*password:/ {print $2; exit}' "${HY2_DIR}/config.yaml")
    fi
    [[ -n "${hy2_password}" ]] || hy2_password=$(gen_random_string 16)
    if [[ ! -x "${HY2_DIR}/hysteria" ]]; then
        if ! curl -fsSL "https://github.com/apernet/hysteria/releases/latest/download/${asset}" -o "${HY2_DIR}/hysteria"; then
            warn "HY2 二进制下载失败，跳过 HY2 安装（不影响面板使用）"
            return 0
        fi
        chmod +x "${HY2_DIR}/hysteria"
    fi
    if [[ ! -f "${CERT_DIR}/hy2.crt" || ! -f "${CERT_DIR}/hy2.key" ]]; then
        if ! openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "${CERT_DIR}/hy2.key" -out "${CERT_DIR}/hy2.crt" -days 3650 \
            -subj "/CN=${HY2_SNI}" -addext "subjectAltName=DNS:${HY2_SNI}" >/dev/null 2>&1; then
            warn "HY2 自签证书生成失败，跳过 HY2 安装（不影响面板使用）"
            return 0
        fi
        chmod 600 "${CERT_DIR}/hy2.key"
    fi
    cat > "${HY2_DIR}/config.yaml" <<EOF
listen: :${HY2_PORT}
tls:
  cert: ${CERT_DIR}/hy2.crt
  key: ${CERT_DIR}/hy2.key
auth:
  type: password
  password: ${hy2_password}
masquerade:
  type: proxy
  proxy:
    url: https://www.yahoo.com
    rewriteHost: true
outbounds:
  - name: tunnel
    type: socks5
    socks5:
      addr: 127.0.0.1:11080
acl:
  inline:
    - tunnel(all)
EOF
    chmod 600 "${HY2_DIR}/config.yaml"
    cat > "${CERT_DIR}/hy2.json" <<EOF
{"name":"PSD-HY2-${HY2_PORT}","port":${HY2_PORT},"password":"${hy2_password}","sni":"${HY2_SNI}"}
EOF
    chmod 600 "${CERT_DIR}/hy2.json"
    cat > /etc/systemd/system/hysteria-psd.service <<EOF
[Unit]
Description=Hysteria2 server for Pansidong (feeds vpngate tunnel via local socks)
After=network.target docker.service

[Service]
ExecStart=${HY2_DIR}/hysteria server -c ${HY2_DIR}/config.yaml
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl enable hysteria-psd >/dev/null 2>&1 || true
    systemctl restart hysteria-psd >/dev/null 2>&1 || true
    if systemctl is-active --quiet hysteria-psd; then
        hy2_installed=1
        log "HY2 高速服务已启动（UDP ${HY2_PORT}，出口走 VPNGate 隧道）"
    else
        warn "HY2 服务未启动，跑 systemctl status hysteria-psd 看日志（不影响面板使用）"
    fi
    return 0
}

write_host_menu() {
    cat > /usr/bin/ml <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

ROOT="/opt/x-mili-docker"
COMPOSE_FILE="${ROOT}/docker-compose.yml"
CONTAINER="ml_app"
RAW_INSTALL="https://raw.githubusercontent.com/cncabc-sketch/pansidong/main/install-docker.sh"

green='\033[0;32m'
yellow='\033[0;33m'
red='\033[0;31m'
plain='\033[0m'

compose() { docker compose -f "${COMPOSE_FILE}" "$@"; }

exec_container() {
    if [[ -t 0 ]]; then
        docker exec -it "${CONTAINER}" "$@"
    else
        docker exec "${CONTAINER}" "$@"
    fi
}

need_compose() {
    [[ -f "${COMPOSE_FILE}" ]] || { echo -e "${red}Docker 版 X-MILI 未安装。${plain}"; exit 1; }
}

run_check() {
    local IPAPI="http://ip-api.com/json/?fields=status,message,country,countryCode,isp,org,as,proxy,hosting,mobile,query"
    ok()   { echo -e "${green}[OK]${plain} $*"; }
    hint() { echo -e "${yellow}[提示]${plain} $*"; }
    bad()  { echo -e "${red}[失败]${plain} $*"; }
    echo "================ 盘丝洞自检 ml check（火眼金睛） ================"
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "${CONTAINER}"; then
        bad "容器 ${CONTAINER} 未在运行。先跑 ml start 启动，或重新安装。"
        return 1
    fi
    ok "容器 ${CONTAINER} 在运行"
    if [[ -c /dev/net/tun ]]; then
        ok "TUN 设备 /dev/net/tun 可用"
    else
        bad "宿主机没有 /dev/net/tun。OpenVZ/LXC 机需在服务商面板手动开启 TUN；KVM 机跑一次 ml restart 试试。"
    fi
    local hy2_port="8444" hy2_p=""
    if [[ -f /root/cert/hy2.json ]]; then
        hy2_p=$(sed -n 's/.*"port"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' /root/cert/hy2.json | head -1)
        [[ -n "${hy2_p}" ]] && hy2_port="${hy2_p}"
    fi
    if systemctl cat hysteria-psd >/dev/null 2>&1; then
        if systemctl is-active --quiet hysteria-psd; then
            ok "HY2 高速服务在运行（hysteria-psd，UDP ${hy2_port}，出口同 VPNGate 隧道）"
        else
            hint "HY2 高速服务未运行：systemctl start hysteria-psd（不影响普通节点使用）"
        fi
    else
        hint "未安装 HY2 高速服务：重跑一键安装脚本可补装（不影响普通节点使用）"
    fi
    local ovpn_running=0
    if docker exec "${CONTAINER}" pgrep -x openvpn >/dev/null 2>&1; then
        ovpn_running=1
    fi
    if docker exec "${CONTAINER}" ip link show tun0 >/dev/null 2>&1; then
        ok "VPNGate 已连接（容器内 openvpn 在跑，tun0 网卡已建立）"
    elif [[ "${ovpn_running}" == "1" ]]; then
        hint "openvpn 在跑但 tun0 未建立：可能正在拨号，稍等 30 秒再跑一次 ml check。"
    else
        bad "VPNGate 未连接：容器内没有 openvpn 进程。请进面板 Xray 配置 → VPNGate，拉节点列表、选个节点点连接。"
    fi
    echo "--- 正在探测本机测试入站并查询出口 IP（ip-api.com，免费）---"
    local found_port="" exit_json="" candidates="11080" extra port json
    if command -v ss >/dev/null 2>&1; then
        extra=$(ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/.*://' | sort -nu | tr '\n' ' ')
        candidates="11080 ${extra}"
    fi
    for port in ${candidates}; do
        case "${port}" in ''|*[!0-9]*) continue;; esac
        if [[ "${port}" -lt 1 || "${port}" -gt 65535 ]]; then continue; fi
        json=$(curl -s --max-time 8 --socks5-hostname "127.0.0.1:${port}" "${IPAPI}" 2>/dev/null || true)
        if [[ -n "${json}" ]] && echo "${json}" | grep -q '"status":"success"'; then
            found_port="${port}"
            exit_json="${json}"
            break
        fi
    done
    if [[ -z "${found_port}" ]]; then
        bad "没找到可用的本机测试入站。"
        echo "  做法：进面板加一个 Mixed 测试入站（例如端口 11080，不设密码，仅本机用、不要在安全组放行），"
        echo "  路由指到 vpngate 出站，保存后重跑 ml check。（VPNGate 未连接时先连节点再建入站。）"
        return 1
    fi
    pick() { echo "${exit_json}" | sed -n "s/.*\"$1\":\s*\"*\([^\",}]*\)\".*/\1/p" | head -1; }
    pick_bool() { echo "${exit_json}" | grep -o "\"$1\":[a-z]*" | head -1 | cut -d: -f2; }
    local ip country cc isp org asn proxy hosting mobile grade reason
    ip=$(pick query); country=$(pick country); cc=$(pick countryCode)
    isp=$(pick isp); org=$(pick org); asn=$(pick as)
    proxy=$(pick_bool proxy); hosting=$(pick_bool hosting); mobile=$(pick_bool mobile)
    echo ""
    echo "出口 IP：${ip}"
    echo "国家：${country} (${cc})"
    echo "运营商：${isp} / ${org}"
    echo "ASN：${asn}"
    echo "标记：proxy=${proxy} hosting=${hosting} mobile=${mobile}"
    grade="良"; reason="标记不明确，介于住宅与机房之间"
    if [[ "${hosting}" == "true" ]]; then
        grade="差"; reason="机房 IP，注册养号不建议用它"
    elif [[ "${proxy}" == "true" ]]; then
        grade="良"; reason="住宅 IP，但被标记为代理（VPNGate 公益节点常见），注册可用、算不上顶级干净"
    elif [[ "${hosting}" == "false" && "${proxy}" == "false" ]]; then
        grade="优"; reason="住宅、无代理标记"
    fi
    echo ""
    if [[ "${grade}" == "优" ]]; then
        ok "简易纯净度：优 —— ${reason}"
    elif [[ "${grade}" == "差" ]]; then
        bad "简易纯净度：差 —— ${reason}（换个 VPNGate 节点再测）"
    else
        hint "简易纯净度：良 —— ${reason}"
    fi
    echo ""
    echo "说明：ip-api 多信号简易自检（住宅/机房/代理标记），不是权威评分；"
    echo "      仅供判断「这个节点能不能拿去注册养号」参考。经测试入站 ${found_port} 测得。"
    echo "======================================================="
}

show_menu() {
    while true; do
        echo -e "
╔──────────────────────────────────────────────╗
│   ${green}盘丝洞 Docker 管理菜单${plain}                    │
│   ${green}1.${plain} 启动容器                               │
│   ${green}2.${plain} 停止容器                               │
│   ${green}3.${plain} 重启面板                               │
│   ${green}4.${plain} 重启 Xray                              │
│   ${green}5.${plain} 查看状态                               │
│   ${green}6.${plain} 查看面板设置                           │
│   ${green}7.${plain} 查看日志                               │
│   ${green}8.${plain} 进入容器 Shell                         │
│   ${green}9.${plain} 更新 Docker 版                         │
│  ${green}10.${plain} 卸载 Docker 版                         │
│  ${green}11.${plain} 自检（火眼金睛：出口/纯净度）          │
│   ${green}0.${plain} 退出                                   │
╚──────────────────────────────────────────────╝"
        read -rp "请输入选项 [0-11]: " num
        case "${num}" in
            1) ml start ;;
            2) ml stop ;;
            3) ml restart ;;
            4) ml restart-xray ;;
            5) ml status ;;
            6) ml settings ;;
            7) ml log ;;
            8) ml shell ;;
            9) ml update ;;
            10) ml uninstall ;;
            11) ml check ;;
            0) exit 0 ;;
            *) echo -e "${red}无效选项${plain}" ;;
        esac
    done
}

case "${1:-menu}" in
    menu)
        need_compose
        show_menu
        ;;
    start)
        need_compose
        compose up -d
        ;;
    stop)
        need_compose
        compose stop
        ;;
    restart)
        need_compose
        compose restart
        ;;
    restart-xray)
        docker kill -s USR1 "${CONTAINER}" >/dev/null
        echo "Xray restart signal sent."
        ;;
    status)
        need_compose
        compose ps
        docker exec "${CONTAINER}" /app/x-ui setting -show true 2>/dev/null || true
        ;;
    settings)
        exec_container /app/x-ui setting -show true
        ;;
    log|logs)
        docker logs -f --tail=200 "${CONTAINER}"
        ;;
    shell)
        exec_container sh
        ;;
    exec)
        shift
        exec_container "$@"
        ;;
    check)
        run_check
        ;;
    update)
        curl -fsSL "${RAW_INSTALL}" | bash
        ;;
    uninstall)
        need_compose
        read -rp "确定卸载 Docker 版盘丝洞？数据目录 /etc/x-ui 会保留 [y/N]: " yn
        [[ "${yn}" == "y" || "${yn}" == "Y" ]] || exit 0
        compose down
        rm -rf "${ROOT}"
        rm -f /usr/bin/ml
        echo "已卸载 Docker 版盘丝洞，数据目录 /etc/x-ui 已保留。"
        ;;
    *)
        exec_container /app/x-ui "$@"
        ;;
esac
EOF
    chmod +x /usr/bin/ml
    sed -i \
        -e "s|ROOT=\"/opt/x-mili-docker\"|ROOT=\"${INSTALL_ROOT}\"|" \
        -e "s|CONTAINER=\"ml_app\"|CONTAINER=\"${CONTAINER_NAME}\"|" \
        -e "s|数据目录 /etc/x-ui 会保留|数据目录 ${DATA_DIR} 会保留|" \
        -e "s|数据目录 /etc/x-ui 已保留|数据目录 ${DATA_DIR} 已保留|" \
        /usr/bin/ml
}

save_installer_copy() {
    if [[ -f "$0" && "$(basename "$0")" == "install-docker.sh" ]]; then
        install -m 755 "$0" "${INSTALL_ROOT}/install-docker.sh" 2>/dev/null || true
    else
        curl -fsSL "${RAW_BASE}/install-docker.sh" -o "${INSTALL_ROOT}/install-docker.sh" || true
        chmod +x "${INSTALL_ROOT}/install-docker.sh" 2>/dev/null || true
    fi
}

print_guide() {
    local info port web_path server_ip
    info=$(container_setting -show true)
    port=$(extract_setting "${info}" "port")
    web_path=$(extract_setting "${info}" "webBasePath")
    port="${port:-2053}"
    web_path=$(normalize_web_path "${web_path}")
    server_ip=$(get_server_ip)

    echo ""
    echo -e "${green}================ 盘丝洞 Docker 安装完成 ================${plain}"
    echo -e "管理命令: ${green}ml${plain}"
    echo -e "面板地址: ${green}http://${server_ip}:${port}${web_path}${plain}"
    if [[ "${panel_credentials_initialized:-0}" == "1" ]]; then
        echo -e "登录账号: ${green}${panel_username}${plain}"
        echo -e "登录密码: ${green}${panel_password}${plain}"
        echo -e "安全后缀: ${green}${web_path}${plain}"
    else
        echo -e "登录信息: ${yellow}已保留现有账号和密码${plain}"
    fi
    echo -e "数据目录: ${yellow}${DATA_DIR}${plain}"
    echo -e "容器名称: ${yellow}${CONTAINER_NAME}${plain}"
    if [[ "${hy2_installed:-0}" == "1" ]]; then
        echo -e "HY2 高速入口: ${green}${server_ip}:${HY2_PORT}${plain}（UDP） 密码: ${green}${hy2_password}${plain} SNI: ${HY2_SNI}"
        echo -e "HY2 提醒: 云厂商安全组记得放行 ${yellow}UDP ${HY2_PORT}${plain}，没放行连不上；Clash 订阅会自动带 PSD-HY2-${HY2_PORT} 节点"
    fi
    echo -e "${green}=========================================================${plain}"
    echo -e "${green}下一步小抄（照着做就能用）：${plain}"
    echo -e "  1. 云厂商安全组放行面板端口 ${port}（还有你准备用的代理端口；装了 HY2 的再放行 UDP ${HY2_PORT}）"
    echo -e "  2. 打开面板 → 落地节点 / VPNGate：选日本节点点连接（或用固定连接选 JP）"
    echo -e "  3. 出站规则：把你的入站路由到 vpngate 出站"
    echo -e "  4. 订阅节点页导出 Clash 订阅（一键导入），导入 Clash 即是住宅出口"
    echo -e "  5. 终端跑 ${green}ml check${plain} 自检出口与纯净度（火眼金睛）"
    echo -e "  6. 想要速度：用订阅里的 PSD-HY2 节点（HY2 走 UDP，国内到海外这段比 Reality 快得多；出口与普通节点相同）"
    echo ""
}

choose_language
preflight_check
is_zh && log "开始安装/更新 Docker 版 ${APP_NAME}" || log "Installing/updating Docker ${APP_NAME}"
is_zh && step 1 6 "安装基础依赖" || step 1 6 "Installing base dependencies"
install_base_deps
is_zh && step 2 6 "安装并检查 Docker" || step 2 6 "Installing/checking Docker"
install_docker
is_zh && step 3 6 "准备 TUN 设备和项目源码" || step 3 6 "Preparing TUN device and source"
prepare_tun
prepare_source
is_zh && step 4 6 "写入 Docker Compose 配置" || step 4 6 "Writing Docker Compose config"
write_compose
save_installer_copy
is_zh && step 5 6 "构建并启动容器" || step 5 6 "Building and starting container"
is_zh && warn "Docker 版会使用 host 网络和 TUN 设备，以支持 Xray/WARP/VPNGate 路由" || warn "Docker uses host network and TUN for Xray/WARP/VPNGate routing"
compose up -d --build
is_zh && step 6 6 "写入主机 ml 菜单并初始化面板" || step 6 6 "Writing host ml menu and initializing panel"
write_host_menu
init_panel_settings
is_zh && log "安装 HY2 高速服务（独立 Hysteria2，出口走 VPNGate 隧道）" || log "Installing HY2 fast inbound (standalone Hysteria2)"
install_hy2
print_guide

if [[ "${panel_credentials_initialized:-0}" == "1" && -t 0 ]]; then
    /usr/bin/ml
fi
