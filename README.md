# Hardened Ubuntu server templates

This is a repository containing [Packer](https://www.packer.io/)
templates to create a hardened [Ubuntu](https://releases.ubuntu.com) server.

There are templates available for creating a
- [Azure virtual machine image](https://learn.microsoft.com/en-us/azure/virtual-machines/linux/build-image-with-packer)
- [QEMU](https://www.qemu.org/) `.qcow2` disk image
- [Vagrant](https://developer.hashicorp.com/vagrant) box for the
  [vagrant-libvirt](https://vagrant-libvirt.github.io/vagrant-libvirt/) provider,
  packaged from the `.qcow2` image

[Ubuntu 26.04 LTS (Resolute Raccoon)](https://cloud-images.ubuntu.com/resolute/)
is the default base image. For the QEMU image, point `var.iso_url` and
`var.iso_checksum` at another directory under
[cloud-images.ubuntu.com](https://cloud-images.ubuntu.com/) to build a different
release, and set `var.release_version` to match. The Azure image is selected
with `image_offer` and `image_sku` in `ubuntu-azure-vars.json`.

The Ansible collection used to make the server a bit more secure is available
in the
[konstruktoid/ansible-collection-hardening](https://github.com/konstruktoid/ansible-collection-hardening)
repository.

The collection is a set of independent, single-purpose roles rather than one
umbrella role, so [config/local.yml](./config/local.yml) selects the roles to
apply and configures them. The `aide`, `chrony`, `disable_ipv6`,
`disable_wireless`, `firewalld`, `selinux` and `ufw` roles are not applied, so
the image has no host firewall. `auditd` runs, but the audit rules of the
collection are not installed (`auditd_apply_audit_rules: false`).

See the Packer
[builders](https://developer.hashicorp.com/packer/docs/builders) and
[post-processors](https://developer.hashicorp.com/packer/docs/post-processors)
documentation on how to rewrite the templates for another platform.

## Usage

### Azure

Requires [Packer](https://www.packer.io/), the Azure CLI (`az`), `jq`,
`curl` and a [Microsoft Azure](https://portal.azure.com/) account.

Ensure the correct values are set in `ubuntu-azure-vars.json` before
validating the configuration and building the image.

[azure_vars_export](azure_vars_export) creates or resets the service
principal, exports the `ARM_*` variables needed to authenticate with Azure,
and detects the caller's public IP address as `MY_IP_ADDRESS` so the build
VM's network security group only allows inbound SSH from that address. It
must be sourced rather than executed, and it expects an existing `az` login.
The credentials are exported into the current shell only; never write them to
disk.

It also creates the resource group named in `ubuntu-azure-vars.json` if it
does not already exist, and assigns the principal the `Contributor` role
scoped to that group. `ARM_LOCATION` (default `northeurope`),
`ARM_SUBSCRIPTION_ID`, `ARM_RESOURCE_GROUP_NAME`, `ARM_PRINCIPAL_NAME` and
`MY_IP_ADDRESS` override the detected or file-derived values.
`ARM_RESOURCE_GROUP_NAME` affects only this script: Packer reads the group from
`ubuntu-azure-vars.json`, so also pass `-var resource_group=<name>`, after
`-var-file`, to `packer validate` and `packer build`.

```json
{
  "image_offer": "ubuntu-26_04-lts",
  "image_sku": "server",
  "principal_name": "PackerPrincipal",
  "resource_group": "PackerGroup",
  "vm_size": "Standard_D2s_v3"
}
```

```sh
az login --use-device-code --tenant <tenant_id>
source azure_vars_export

packer init -upgrade ubuntu-hardened-azure.pkr.hcl
packer validate -var-file ubuntu-azure-vars.json ubuntu-hardened-azure.pkr.hcl
packer build -timestamp-ui -var-file ubuntu-azure-vars.json ubuntu-hardened-azure.pkr.hcl
```

The Azure build generates the same SPDX (`.spdx.json`) and CycloneDX
(`.cdx.json`) SBOMs as the local build and downloads them to a timestamped
subdirectory under `output`, named after the managed image.

### Local qcow2 image

Requires [Packer](https://www.packer.io/), [QEMU](https://www.qemu.org/), a tool
that creates ISO images, such as `xorriso` or `mkisofs`, and OVMF, the
[EDK II](https://github.com/tianocore/edk2) UEFI firmware, which is the `ovmf`
package on Debian and Ubuntu.

`build_box.sh` also checks that `shellcheck`, `ssh-keygen` and `sha256sum`
are on `PATH`, and runs `shellcheck` over the repository's shell scripts
before it builds anything.

To build the image, run `bash build_box.sh`. The script generates a throwaway
SSH keypair, then builds [ubuntu-hardened-qemu.pkr.hcl](./ubuntu-hardened-qemu.pkr.hcl):
Packer boots the official Ubuntu cloud image in QEMU and configures it on
first boot from a
[NoCloud](https://cloudinit.readthedocs.io/en/latest/reference/datasources/nocloud.html)
`cidata` seed built from [seed/user-data.pkrtpl.hcl](./seed/user-data.pkrtpl.hcl)
and [seed/meta-data](./seed/meta-data). There is no unattended installer step:
the cloud image is copied, resized to `var.disk_size` and grown by `growpart`.
The build fetches the cloud image, the pinned Ansible collections and the pinned
Syft release. It also installs Ubuntu package updates and the current
`ansible-core` release from PyPI, neither of which is pinned, so two builds from
the same commit can differ.

[scripts/upgrade.sh](./scripts/upgrade.sh) runs first: it installs the package
updates and reboots into the newest kernel, because `scripts/cleanup.sh` removes
every other one. The build fails if a newer kernel than the running one is
installed at cleanup.

The build VM gets 4 GB of memory (`var.memory`); with 2 GB the Syft SBOM scan is
killed and the build fails.

A build takes roughly twenty minutes on a host with a usable `/dev/kvm`, and
writes a compressed image of about 530 MB, backed by a 20 GB virtual disk
(`var.disk_size`).

Near the end of the build, an SBOM of the image is generated with
[Syft](https://github.com/anchore/syft) using
[scripts/sbom.sh](./scripts/sbom.sh). It runs before
[scripts/cleanup.sh](./scripts/cleanup.sh), which has to stay last so the
ephemeral provisioning keypair is always stripped, so the SBOM is a pre-cleanup
snapshot and still lists packages and files that cleanup then purges.

Both templates also declare `scripts/cleanup.sh` as an
`error-cleanup-provisioner`, so the keypair is stripped even when an earlier
provisioner fails and the build is run with `-on-error=run-cleanup-provisioner`.

The generated `.qcow2` disk image, the libvirt Vagrant box (`.box`) packaged
from it, its SPDX (`.spdx.json`) and CycloneDX (`.cdx.json`) SBOM files, and a
`CHECKSUMS` file covering those four are
stored in a timestamped subdirectory under `output`. The build's serial
console log (`serial.log`) and the guest's UEFI variable store
(`efivars.fd`) are left there as well.

By default the image ships with a single `ubuntu` account (password
`ubuntu`, see `var.password`/`var.password_hash`) and no persisted SSH keys.

`config/local.yml` sets `sshd_password_authentication: false`, so the built
image never accepts a password over SSH. Pass the public keys you intend to
log in with, otherwise the image has no SSH access until
[cloud-init](#deploying-with-cloud-init) adds a key: the ephemeral keypair
Packer provisions over is always stripped by
[scripts/cleanup.sh](./scripts/cleanup.sh) before the build finishes.

```sh
bash build_box.sh -var 'ssh_authorized_keys=["ssh-ed25519 AAAA... you@example.com"]'
```

An RSA key has to be at least 4096 bits, since the image's `sshd` refuses shorter ones.

Extra arguments given to `build_box.sh` are passed through to `packer validate`
and `packer build`.

An image built without `ssh_authorized_keys` is still reachable on the serial
console, where `login` authenticates against `/etc/shadow` and is unaffected
by the `sshd` setting. That is the recovery path, and it is why the account
keeps a password at all.

> **Note**
> That password is a published default and it survives into the built image.
> It is meant for local testing. For anything else, override `var.password`
> and `var.password_hash` together, generating the hash with
> `openssl passwd -6`.

### Verification

Images are built locally rather than in CI, so a `.qcow2` file carries no
provenance of its own; verify it against the `CHECKSUMS` file written beside
it.

What is attested is the build definition.
[.github/workflows/slsa.yml](./.github/workflows/slsa.yml) runs on a push to
`main` or `master`, on a `v*` tag, and on a published release. It checksums
the templates, `build_box.sh`, `run_qemu.sh`, `azure_vars_export`, `scripts/`,
`tools/`, `config/`, `seed/`, `vagrant/` and `ubuntu-azure-vars.json` into a single
`hardened-images.sha256` file, and that file is the subject of the
[SLSA](https://slsa.dev/) build level 3 provenance generated by
[slsa-github-generator](https://github.com/slsa-framework/slsa-github-generator).

Both appear on the
[SLSA workflow runs](https://github.com/konstruktoid/hardened-images/actions/workflows/slsa.yml),
where the `hardened-images.sha256` artifact is kept for five days. For a tag,
the provenance is uploaded as a release asset by the generator, and the
`hardened-images.sha256` file is attached to the same release by the
workflow's `release` job.

## Using the qcow2 image

[run_qemu.sh](./run_qemu.sh) boots a built image with the same OVMF UEFI
firmware the build used and forwards a local port to the guest's SSH server.
With no argument it picks the most recently modified image under `output`:

```sh
bash run_qemu.sh
bash run_qemu.sh ./output/<build>/<build>.qcow2
```

`OVMF_CODE`, `OVMF_VARS_TEMPLATE`, `SSH_PORT` and `VM_MEMORY` can be set in the
environment to override the defaults. The script falls back to software
emulation, with a warning, when `/dev/kvm` is not usable.

The guest runs with `-snapshot`, so everything written during a session is
discarded when the VM stops and the `.qcow2` stays byte-identical to what
`CHECKSUMS` records. Booting an image to inspect it therefore cannot invalidate
its checksum. Remove the flag if a session needs to persist across reboots.

Once booted, connect over SSH as the `ubuntu` user with a key passed via
`ssh_authorized_keys` at build time. The image does not accept passwords over
SSH:

```sh
ssh -p 2222 ubuntu@localhost
```

An image built without such a key has no SSH access. Log in instead on the
serial console the script attaches to stdio, as `ubuntu` with the password
`ubuntu` (see [Local qcow2 image](#local-qcow2-image)).

### Deploying with cloud-init

The image keeps cloud-init and the `default_user` settings that Ubuntu ships in
`/etc/cloud/cloud.cfg`, which include `NOPASSWD:ALL`. Whether `sudo` asks for a
password therefore depends on the cloud-init data supplied at deployment:

- Without any cloud-init data, `sudo` asks for the password of the `ubuntu`
  account.
- With user data that has no `users` list, for example only a top-level
  `ssh_authorized_keys`, cloud-init grants `ubuntu` passwordless `sudo` and locks
  its password. A locked password also prevents login on the serial console.

To add a key and keep password-protected `sudo`, list the account explicitly:

```yaml
#cloud-config
users:
  - name: ubuntu
    lock_passwd: false
    ssh_authorized_keys:
      - "ssh-ed25519 AAAA... you@example.com"
```

The password remains the one set at build time, so override the published
default as described in [Local qcow2 image](#local-qcow2-image).

## Using the Vagrant box

The QEMU build also packages the image as a `libvirt` Vagrant box with the
Packer [vagrant post-processor](https://developer.hashicorp.com/packer/integrations/hashicorp/vagrant/latest/components/post-processor/vagrant),
written beside the `.qcow2` as `<build>.box`. Skip it with
`bash build_box.sh -except=vagrant`.

The box is the same hardened image, not a conventional Vagrant base box: there
is no `vagrant` account, no Vagrant insecure key, and `sudo` still asks for a
password unless [cloud-init data](#deploying-with-cloud-init) changes that.
[vagrant/Vagrantfile](./vagrant/Vagrantfile) is packaged with the box
and accounts for these differences by logging in as `ubuntu`, disabling key insertion, the
default `/vagrant` synced folder and Vagrant's `/etc/fstab` edit, and booting
with OVMF on a `q35` machine. Anything that needs passwordless `sudo` in the guest, such as
`config.vm.hostname`, private networks or synced folders, does not work. The same
applies to `vagrant halt`: use `vagrant halt --force`, or shut the guest down from
inside it.

Build the image with `ssh_authorized_keys`, otherwise `vagrant up` times out
waiting for SSH, and point Vagrant at the matching private key:

```sh
vagrant box add --name hardened-ubuntu ./output/<build>/<build>.box
```

```ruby
Vagrant.configure("2") do |config|
  config.vm.box = "hardened-ubuntu"
  config.ssh.private_key_path = "~/.ssh/id_ed25519"
end
```

The packaged Vagrantfile expects the Debian and Ubuntu OVMF path
`/usr/share/OVMF/OVMF_CODE_4M.fd` and keeps one UEFI variable store per project
directory under `/var/lib/libvirt/qemu/nvram/`. Set `libvirt.loader` in the
project Vagrantfile on other distributions, and give each machine its own
`libvirt.nvram` in a multi-machine Vagrantfile. A build with a non-default
`var.username` also needs `config.ssh.username` set to match.

## Repository structure

```sh
.
├── .agents
│   ├── instructions      # Path-scoped security and quality rules
│   └── skills            # Agent skills, vendored from agent-instructions-skills
├── .claude
│   ├── rules             # Symlinks to .agents/instructions, for Claude Code
│   └── skills            # Symlinks to .agents/skills, for Claude Code discovery
├── .github
│   └── workflows         # Lint, SLSA provenance, Scorecard, dependency review,
│                         # issue assignment
├── .ansible-lint         # ansible-lint profile and exclusions
├── .pre-commit-config.yaml  # gitleaks, shellcheck, ansible-lint, packer fmt
├── AGENTS.md             # Repository guidance for coding agents
├── azure_vars_export     # Sourced: exports ARM_* credentials and MY_IP_ADDRESS
├── build_box.sh          # Builds the local .qcow2 image and Vagrant box
├── CLAUDE.md             # Imports AGENTS.md for Claude Code
├── config
│   ├── ansible.cfg
│   ├── local.yml         # Selects and configures konstruktoid.hardening roles
│   └── requirements.yml  # konstruktoid.hardening and its dependencies
├── seed
│   ├── meta-data
│   └── user-data.pkrtpl.hcl  # cloud-init NoCloud configuration
├── instructions          # Coding, writing and governance standards, vendored
│                         # from agent-instructions-skills
├── LICENSE
├── run_qemu.sh           # Boots a built image locally
├── scripts
│   ├── azure.sh          # Azure-specific image preparation
│   ├── cleanup.sh        # Strips build leftovers; must always run last
│   ├── hardening.sh      # Runs the Ansible provisioning step
│   ├── sbom.sh           # Generates SPDX and CycloneDX SBOMs with Syft
│   └── upgrade.sh        # Upgrades packages and reboots; must always run first
├── SECURITY.md
├── tools
│   └── vendor-agent-standards.sh  # Re-vendors instructions/ and .agents/skills
├── ubuntu-azure-vars.json
├── ubuntu-hardened-azure.pkr.hcl
├── ubuntu-hardened-qemu.pkr.hcl
└── vagrant
    └── Vagrantfile       # Packaged into the libvirt Vagrant box
```

## Development

Both templates are formatted with `packer fmt` and must validate before they
are built; `build_box.sh` runs `packer validate` itself. The same checks run in
CI via [.github/workflows/lint.yml](./.github/workflows/lint.yml), which covers
`packer fmt`/`validate`, `shellcheck`, `bash -n` syntax checks, `actionlint`,
`zizmor` and `ansible-lint`.

Locally, install the hooks with `pre-commit install`, or run the whole set with
`pre-commit run --all-files`.

The pinned versions that a build depends on are set in the templates:

| Pinned thing | Where |
|---|---|
| Packer core and plugins | `packer` block in each `*.pkr.hcl` |
| `konstruktoid.hardening` collection tag | `var.hardening_collection_version` |
| The collection and its dependencies, for build and lint | `config/requirements.yml` |
| Syft | `var.syft_version` |
| Ubuntu cloud image and its checksum | `var.iso_url` / `var.iso_checksum` (QEMU only) |
| `ansible-core` | Not pinned; `scripts/hardening.sh` installs the current release |
| Agent skills and instructions | `DEFAULT_UPSTREAM_REF` / `DEFAULT_UPSTREAM_COMMIT` in `tools/vendor-agent-standards.sh` |

The cloud image is pinned to a dated release directory, which Ubuntu eventually
removes. To move to a newer one, verify its checksum file and then update
`var.iso_url` and `var.iso_checksum` together. The keyring is part of the
`ubuntu-keyring` package:

```sh
release="https://cloud-images.ubuntu.com/resolute/<date>"
curl -fsSO "${release}/SHA256SUMS" -fsSO "${release}/SHA256SUMS.gpg"
gpgv --keyring /usr/share/keyrings/ubuntu-cloudimage-keyring.gpg \
  SHA256SUMS.gpg SHA256SUMS \
  && grep 'server-cloudimg-amd64.img$' SHA256SUMS
```

The templates pass the tool versions to the provisioning scripts as environment
variables: both pass `HARDENING_COLLECTION_VERSION`, `SYFT_VERSION` and
`BUILD_USERNAME`, the Azure template also passes `ANSIBLE_CONFIG`, and the QEMU
template also passes `POWEROFF_AFTER_CLEANUP`. The
password sudo authenticates with is passed the same way, as `SUDO_PASSWORD` in
the provisioner environment file (`use_env_var_file`), so it never appears in
the command Packer logs or in the guest's process list, and `--preserve-env`
omits it so sudo drops it before the script runs. For the same reason the QEMU
build powers the machine off from `scripts/cleanup.sh`, which already runs as
root, and its `shutdown_command` is a bare `true` that only makes Packer wait
for that poweroff.
`scripts/hardening.sh` (collection tag and username), `scripts/sbom.sh` (Syft)
and `scripts/cleanup.sh` (username) each carry a matching fallback default so
they still run standalone. Change the version in the template variable, then keep
those defaults in sync with it.

`config/requirements.yml` pins `konstruktoid.hardening` itself together with
every collection it depends on, transitively. The templates upload it and
`scripts/hardening.sh` installs the whole file with `--no-deps` before
reinstalling the collection at the template's tag. `ansible-galaxy` therefore
installs only the listed versions, unless `hardening_collection_version` is
overridden with another tag. The pins are Git tags, which upstream can move, not
commit hashes. The `ansible-lint` job
in CI installs the same file, which is what makes the collection's roles
resolvable when the playbook is linted. Bumping the collection version means
checking that file against the upstream `galaxy.yml` and `requirements.yml` for
the new tag.

The contents of `instructions/` and `.agents/skills/` are vendored copies of
[konstruktoid/agent-instructions-skills](https://github.com/konstruktoid/agent-instructions-skills)
and carry the upstream commit in a header comment. The script verifies that the
ref still resolves to the pinned commit before it replaces anything. Do not edit
them in place; bump `DEFAULT_UPSTREAM_REF` and `DEFAULT_UPSTREAM_COMMIT` and
re-run (the script also takes a ref as its first argument and the commit it must
resolve to as its second, for a one-off run):

```sh
bash tools/vendor-agent-standards.sh
```

## Contributing

Do you want to contribute? Great! Contributions are always welcome,
no matter how large or small. If you found something odd, feel free to submit a
issue, improve the code by creating a pull request, or by
[sponsoring this project](https://github.com/sponsors/konstruktoid).

## License

Apache License Version 2.0

## Author Information

[https://github.com/konstruktoid](https://github.com/konstruktoid "github.com/konstruktoid")
