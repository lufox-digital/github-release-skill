- `validate-pre-release.sh` warns about old lightweight version tags and fails only when the newest version
  tag is lightweight. A published tag cannot be changed, so a repository with old ones failed the check
  before every release
