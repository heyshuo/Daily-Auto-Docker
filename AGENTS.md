# 项目约定

本项目是 Daily-Auto 的容器化封装，只负责打包、运行和部署。上游代码在别处维护，不要在本仓库里改它。

上游地址 <https://github.com/gdemoni/Daily-Auto> ，旧地址 <https://github.com/gdemoni/workbuddy-Auto> 是同一个项目。

## 不要动

以下目录和文件属于上游，保持原样，不要修改、不要格式化、不要重构。

`platforms/`
`README.md`
`LICENSE`
`CONTRIBUTING.md`
`CODE_OF_CONDUCT.md`
`SECURITY.md`
`.gitignore`
`wb_refresh_tokens.example.jsonc`
`.github/workflows/daily.yml`
`.github/workflows/codearts-auto.yml`
`.github/workflows/qoder-cn.yml`
`.github/workflows/trae-cn.yml`
`.github/ISSUE_TEMPLATE/`
`.github/pull_request_template.md`

签到逻辑、平台适配、凭证处理都在这些文件里。它们由上游更新，本仓库只做跟随。发现问题时先说明，等用户确认再动。

本仓库自己的文件可以改。

`Dockerfile`
`docker-entrypoint.sh`
`.dockerignore`
`.gitattributes`
`.github/workflows/docker.yml`
`extract-token.ps1`
`k8s/`
`AGENTS.md`

## 改的时候

改动只落在封装层。改 Docker 构建就动 Dockerfile 和 entrypoint，改部署就动 k8s 清单，改镜像发布就动 docker.yml。不要把平台脚本拷进本仓库再改，不要往 platforms/ 里加东西。

跟随上游时只同步上游文件，不要顺手改上游的内容。同步前先看上游仓库对应文件，有差异就先说明。

不要提交真实凭证、Token、手机号、AK/SK。未经用户明确允许，不要提交或 push。
