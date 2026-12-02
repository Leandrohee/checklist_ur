#!/usr/bin/env bash
# ==============================================================================
# Script: detect-changes.sh
# Finalidade:
#   Detectar arquivos alterados no evento atual do GitHub Actions e emitir
#   flags booleanas ("true" | "false") para que cada etapa da pipeline
#   (lint, build, deploy) seja executada apenas quando alterações relevantes
#   ocorrerem no repositório.
#
# Variáveis de ambiente esperadas:
#   - EVENT_NAME: nome do evento GitHub (push, pull_request, workflow_dispatch)
#   - FORCE_ALL: "true" para forçar a execução de todas as etapas
#   - BEFORE_SHA: hash do commit anterior no evento push
#   - AFTER_SHA: hash do commit atual (HEAD)
#   - BASE_REF: branch base em eventos pull_request
#   - CHANGED_FILES_OVERRIDE: (opcional) lista de arquivos para simulação/teste
#
# Saídas gravadas em $GITHUB_OUTPUT:
#   - run_lint, run_build, run_deploy ("true" | "false")
# ==============================================================================
set -euo pipefail

# Emite as flags calculadas para o arquivo $GITHUB_OUTPUT (ou stdout localmente).
emit_outputs() {
  local run_lint="$1"
  local run_build="$2"
  local run_deploy="$3"
  local target="${GITHUB_OUTPUT:-/dev/stdout}"

  {
    echo "run_lint=${run_lint}"
    echo "run_build=${run_build}"
    echo "run_deploy=${run_deploy}"
  } >> "${target}"

  echo "Gatilhos calculados -> run_lint=${run_lint}, run_build=${run_build}, run_deploy=${run_deploy}"
}

# Resolve a lista de arquivos modificados conforme o evento GitHub atual.
# Retorna código 2 quando não há histórico comparável (commit inicial/force-push).
resolve_changed_files() {
  if [[ -n "${CHANGED_FILES_OVERRIDE:-}" ]]; then
    printf '%s\n' "${CHANGED_FILES_OVERRIDE}"
    return 0
  fi

  if [[ "${EVENT_NAME:-}" == "pull_request" && -n "${BASE_REF:-}" ]]; then
    git fetch --no-tags --depth=1 origin "${BASE_REF}" >/dev/null 2>&1 || true
    git diff --name-only "origin/${BASE_REF}...HEAD"
    return 0
  fi

  local zero_sha="0000000000000000000000000000000000000000"
  if [[ -z "${BEFORE_SHA:-}" || "${BEFORE_SHA}" == "${zero_sha}" ]]; then
    return 2
  fi

  if ! git cat-file -e "${BEFORE_SHA}^{commit}" 2>/dev/null; then
    return 2
  fi

  git diff --name-only "${BEFORE_SHA}" "${AFTER_SHA:-HEAD}"
}

# Helper reutilizável (DRY) para verificar se algum arquivo casa com uma lista de regex.
matches_any_pattern() {
  local changed_files="$1"
  shift
  local pattern

  for pattern in "$@"; do
    if printf '%s\n' "${changed_files}" | grep -Eq "${pattern}"; then
      return 0
    fi
  done

  return 1
}

main() {
  if [[ "${FORCE_ALL:-false}" == "true" ]]; then
    echo "FORCE_ALL ativo: executando todas as etapas da pipeline."
    emit_outputs "true" "true" "true"
    return 0
  fi

  local changed_files=""
  local diff_status=0
  changed_files="$(resolve_changed_files)" || diff_status=$?

  if [[ "${diff_status}" -eq 2 ]]; then
    echo "Histórico anterior indisponível (commit inicial ou force-push): executando todas as etapas."
    emit_outputs "true" "true" "true"
    return 0
  fi

  if [[ -z "${changed_files}" ]]; then
    echo "Nenhum arquivo alterado detectado: etapas condicionais serão puladas."
    emit_outputs "false" "false" "false"
    return 0
  fi

  echo "Arquivos alterados detectados:"
  printf '%s\n' "${changed_files}" | sed 's/^/  - /'

  # Arquivos estruturais que impactam tanto o lint quanto o build da aplicação.
  local -a shared_patterns=(
    '^package\.json$'
    '^package-lock\.json$'
    '^tsconfig\.json$'
    '^next\.config\.(ts|js|mjs)$'
    '^\.github/workflows/main\.yml$'
    '^\.github/changes/'
    '^\.github/setup/'
  )

  # Padrões que exigem execução da etapa de lint (código TS/JS e configuração ESLint).
  local -a lint_patterns=(
    "${shared_patterns[@]}"
    '^eslint\.config\.(mjs|js|ts)$'
    '^src/.*\.(ts|tsx|js|jsx|mjs|cjs)$'
    '^\.github/workflows/lint\.yml$'
    '^\.github/lint/'
  )

  # Padrões que exigem novo build estático (código, dados JSON, estilos, assets e deploy).
  local -a build_patterns=(
    "${shared_patterns[@]}"
    '^postcss\.config\.(mjs|js|ts)$'
    '^src/'
    '^public/'
    '^\.github/workflows/build\.yml$'
    '^\.github/build/'
    '^\.github/workflows/deploy\.yml$'
    '^\.github/deploy/'
  )

  local run_lint="false"
  local run_build="false"
  local run_deploy="false"

  if matches_any_pattern "${changed_files}" "${lint_patterns[@]}"; then
    run_lint="true"
  fi

  if matches_any_pattern "${changed_files}" "${build_patterns[@]}"; then
    run_build="true"
  fi

  # O deploy no GitHub Pages consome o artefato gerado pelo build na mesma execução;
  # por isso só roda quando houver build e o evento não for pull_request.
  if [[ "${run_build}" == "true" && "${EVENT_NAME:-}" != "pull_request" ]]; then
    run_deploy="true"
  fi

  emit_outputs "${run_lint}" "${run_build}" "${run_deploy}"
}

main "$@"
