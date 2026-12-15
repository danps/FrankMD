# Fork danps/FrankMD

Fork de [akitaonrails/FrankMD](https://github.com/akitaonrails/FrankMD) (MIT) com
funcionalidades próprias. Este arquivo existe apenas no branch `danps`.

## O que o fork adiciona

| Funcionalidade | Branch | Status no upstream |
|---|---|---|
| Exportar nota em PDF pelo menu ⋯, via Gotenberg (`PDF_RENDER_URL`) | `feature/pdf-export` | não proposto |

## Branches

```
upstream/master ──► master ──► feature/pdf-export ─┐
                       │                           ▼
                       └─────────────────────────► danps ──► imagem no Harbor
```

| Branch | Papel | Regra |
|---|---|---|
| `master` | Espelho do `akitaonrails/FrankMD` | Só fast-forward. Nunca commitar direto. |
| `feature/<nome>` | Uma funcionalidade, baseada no `master` | Diff pequeno e com testes, no padrão do upstream (AGENTS.md), para poder virar PR no upstream. |
| `danps` | Produção: `master` + features + arquivos do fork | Recebe `master` e as features por merge (nunca rebase nem force push). Cada push publica a imagem. |

Arquivos que só existem no `danps` (não conflitam com o upstream):
`FORK.md`, `script/fork-sync.sh`, `.github/workflows/danps-*.yml`.

## Imagem

O workflow `danps-image.yml` roda os testes (Ruby, JS e RuboCop) e publica em:

```
reg.danps.dev/library/frankmd:latest
reg.danps.dev/library/frankmd:<versão do upstream>-danps   # ex.: 1.16.2-danps
reg.danps.dev/library/frankmd:sha-<commit>
```

Configuração necessária no repositório (Settings → Secrets and variables → Actions):

- `HARBOR_USERNAME` / `HARBOR_PASSWORD`: conta robô do Harbor com permissão de push.
- Opcional: variáveis `HARBOR_REGISTRY` e `HARBOR_PROJECT`.
- Em forks, o GitHub Actions começa desativado: habilitar em Actions.

O workflow `docker-publish.yml` do upstream (Docker Hub) só roda em tags `v*`, que
o fork não publica, então fica inativo.

## Rotina de atualização

**Pelo GitHub (manual):** em Actions → *Upstream sync* → *Run workflow*,
`danps-upstream-sync.yml` faz o merge do `upstream/master` num branch
`sync/upstream` e abre um PR para o `danps`. Não há agendamento: o PR só é
criado quando você roda o workflow.

1. Ler o changelog/commits do upstream no PR.
2. Se o PR tiver conflito (o job falha), usar o caminho local abaixo.
3. Fazer o merge do PR. O push no `danps` roda os testes e publica a imagem.
4. Atualizar o servidor (abaixo).

**Local:**

```bash
cd ~/projects/FrankMD
script/fork-sync.sh            # master <- upstream (ff) e danps <- master (merge)
# testes (ver abaixo)
git push origin danps
```

Para manter uma feature pronta para PR no upstream:

```bash
git switch feature/pdf-export
git rebase master
git push --force-with-lease origin feature/pdf-export   # branch só seu, sem imagem
git switch danps && git merge --no-edit feature/pdf-export
```

### Onde os conflitos costumam aparecer

A feature de PDF toca arquivos que o upstream edita com frequência. Em conflito,
manter as duas mudanças:

| Arquivo | O que o fork adiciona |
|---|---|
| `app/models/config.rb` | chaves `pdf_*` no `SCHEMA`, `SENSITIVE_KEYS`, seção `# PDF Export` do template, `feature_available?("pdf_export")` e `CONFIG_VERSION`. Se o upstream também subir `CONFIG_VERSION`, usar o maior valor + 1. |
| `config/locales/*.yml` | `header.export_pdf`, `status.generating_pdf`, `errors.pdf_export_*`. O teste `translation_coverage_test.rb` acusa chave faltando. |
| `app/helpers/workspace_helper.rb` | linha da ação `pdf` e `pdf_export_available?`. |
| `app/javascript/controllers/app_controller.js` | import de `lib/pdf_export` e o método `exportPdf()`. |
| `app/javascript/controllers/preview_controller.js` | método `renderForExport()`. |
| `README.md`, `.env.example`, `docker-compose.yml` | documentação e variáveis `PDF_*`. |

Arquivos só da feature (sem conflito): `app/services/pdf_export_service.rb`,
`app/controllers/pdf_exports_controller.rb`, `app/javascript/lib/pdf_export.js`,
`lib/pdf_export/document.css` e os testes correspondentes.

Se o upstream mudar o pipeline de renderização do preview
(`lib/markdown_line_mapper.js`, `math_renderer.js`, `code_block_highlighter.js`),
conferir se o `renderForExport()` ainda produz o mesmo HTML do preview.

## Testes

Sem Ruby local, rodar no container (as gems ficam em cache em `~/.cache/frankmd-bundle`):

```bash
docker run --rm -u $(id -u):$(id -g) -e HOME=/tmp -e BUNDLE_PATH=/bundle \
  -v ~/.cache/frankmd-bundle:/bundle -v "$PWD":/app -w /app ruby:3.4.13 \
  bash -c 'bundle install --quiet && bin/rails tailwindcss:build && bin/rails test && bin/rubocop'
npm ci && npx vitest run
```

## Servidor

O stack fica em `~/shell_script/apps/frankmd`. Para usar a imagem do fork:

```yaml
services:
  frankmd:
    image: reg.danps.dev/library/frankmd:latest
    environment:
      PDF_RENDER_URL: ${PDF_RENDER_URL:-}           # ex.: http://gotenberg-server:3000
      PDF_RENDER_USERNAME: ${PDF_RENDER_USERNAME:-}
      PDF_RENDER_PASSWORD: ${PDF_RENDER_PASSWORD:-}
    networks: [default, traefik-public, gotenberg-net]
```

Atualizar: `docker compose pull && docker compose up -d`.

**Voltar para a imagem oficial:** trocar `image:` para `akitaonrails/frankmd:latest`.
As notas são arquivos em disco e as chaves `pdf_*` são ignoradas pela versão oficial
(a seção extra no `.fed` fica só como comentário), então a volta é segura.

## Contribuir de volta

Se a feature for aceita no upstream, ela chega pelo `master` e o branch
`feature/<nome>` pode ser apagado. Se todas as features forem aceitas, o fork pode
voltar a usar a imagem oficial.
