# Shared helpers. Source this: `source scripts/env.sh`
MASTERS="yb-1:7100,yb-2:7100,yb-3:7100"

# ysql [node] [ysqlsh args...]  -> runs ysqlsh inside a node container
ysql() {
  local node="${1:-yb-1}"; shift || true
  docker exec -i "$node" bin/ysqlsh -h "$node" -U yugabyte -d yugabyte "$@"
}

# ybadmin <command...>  -> runs yb-admin against all three masters (from yb-1, or yb-2 if yb-1 is down)
ybadmin() {
  local node=yb-1
  docker exec yb-1 true 2>/dev/null || node=yb-2
  docker exec "$node" bin/yb-admin -master_addresses "$MASTERS" "$@"
}
