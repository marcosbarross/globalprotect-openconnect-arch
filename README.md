# globalprotect-openconnect-arch

Repositório pessoal de empacotamento e build automático do [`yuezk/GlobalProtect-openconnect`](https://github.com/yuezk/GlobalProtect-openconnect) para **Arch Linux (`x86_64`)**.

## Como funciona

- **100% compilado do código-fonte na sua própria conta GitHub:** o workflow no GitHub Actions roda dentro da imagem oficial `archlinux:base-devel`, clona a tag da release oficial do upstream (`v<pkgver>`), inicializa os submódulos (`openconnect`, `libxml2`) e compila com `cargo build --frozen --release` (sem baixar binários pré-compilados de terceiros).
- **Atualização automática a cada nova release:** a cada 6 horas o workflow verifica `releases/latest` do `yuezk/GlobalProtect-openconnect`. Quando sai uma nova versão estável:
  1. Compila o pacote `.pkg.tar.zst` em Arch Linux atualizado (`pacman -Syu`).
  2. Gera o banco de dados do repositório `pacman` (`repo-add`) e publica no **GitHub Pages**.
  3. Atualiza o `PKGBUILD` na branch `main` e cria uma **GitHub Release** com o `.pkg.tar.zst` e `.sha256` anexados.
- **Rebuild sob demanda (soname bumps do Arch):** se alguma biblioteca do Arch atualizar (ex.: `nettle`/`libhogweed.so`), basta rodar o workflow manualmente em **Actions → Build and Publish Arch Package → Run workflow** marcando `force_rebuild: true` (isso incrementa o `pkgrel` automaticamente).

---

## Configuração inicial (uma única vez)

### 1. Criar o repositório no GitHub e subir os arquivos

Crie um repositório **público** no seu GitHub (ex.: `globalprotect-openconnect-arch`) para poder usar o GitHub Pages gratuito:

```bash
git init -b main
git add .
git commit -m "chore: initial Arch packaging and CI workflow"
git remote add origin git@github.com:<SEU_USUARIO>/globalprotect-openconnect-arch.git
git push -u origin main
```

### 2. Ativar o GitHub Pages com GitHub Actions

No GitHub, acesse:
- **Settings → Pages → Build and deployment → Source:** selecione **GitHub Actions**.

### 3. Executar o primeiro build

Vá em **Actions → Build and Publish Arch Package → Run workflow** e clique em **Run workflow**.
Ao concluir, o repositório `pacman` estará publicado em:

```text
https://<SEU_USUARIO>.github.io/globalprotect-openconnect-arch/x86_64
```

---

## Como usar no seu Arch Linux

### 1. Adicionar o repositório no `/etc/pacman.conf`

Edite `/etc/pacman.conf` e adicione o bloco abaixo **acima** de `[extra]` (para o `pacman` priorizar o seu repositório sobre o `extra/globalprotect-openconnect`):

```ini
[globalprotect-openconnect]
SigLevel = Optional TrustAll
Server = https://<SEU_USUARIO>.github.io/globalprotect-openconnect-arch/$arch
```

### 2. Instalar (migrando do AUR `globalprotect-openconnect-git`)

```bash
sudo pacman -Syu globalprotect-openconnect
```

O `pacman` vai perguntar se deseja substituir `globalprotect-openconnect-git` por `globalprotect-openconnect` — basta confirmar. A partir daí, um simples `sudo pacman -Syu` manterá o pacote atualizado sempre que sair uma nova release.

---

## (Opcional) Assinatura GPG dos pacotes

Por padrão o repositório usa HTTPS do GitHub Pages com `SigLevel = Optional TrustAll`.
Se quiser assinar criptograficamente o pacote e o banco de dados do `pacman`:

1. Gere uma chave GPG dedicada ao CI (ex.: `gpg --full-generate-key`).
2. Exporte a chave privada em ASCII armor (`gpg --armor --export-secret-keys <KEY_ID>`) e cadastre em **Settings → Secrets and variables → Actions**:
   - `GPG_PRIVATE_KEY`: conteúdo da chave privada
   - `GPG_PASSPHRASE`: senha da chave (se houver)
3. No próximo build, o workflow assinará automaticamente o `.pkg.tar.zst` e o `.db`, além de publicar a chave pública em `https://<SEU_USUARIO>.github.io/globalprotect-openconnect-arch/pubkey.asc`.
4. Na sua máquina Arch, importe e confie na chave:
   ```bash
   curl -fsSL https://<SEU_USUARIO>.github.io/globalprotect-openconnect-arch/pubkey.asc | sudo pacman-key --add -
   sudo pacman-key --lsign-key <KEY_FINGERPRINT>
   ```
5. Altere no `/etc/pacman.conf`:
   ```ini
   SigLevel = Required DatabaseOptional
   ```

---

## Estrutura do projeto

- [`PKGBUILD`](PKGBUILD): receita do pacote Arch Linux (`x86_64`) apontando para a tag oficial `v${pkgver}`.
- [`gp.install`](gp.install): hooks `post_install`, `post_upgrade` e `post_remove` (MIME/desktop database e limpeza de `/var/lib/gpclient`).
- [`scripts/ci-build.sh`](scripts/ci-build.sh): script executado dentro do container `archlinux:base-devel` para compilar, validar binários e montar o repositório `pacman`.
- [`.github/workflows/release.yml`](.github/workflows/release.yml): workflow do GitHub Actions (detecção de release, build, commit/release e deploy no GitHub Pages).
