# Changelog

## [1.3.1](https://github.com/Diaszano/handsfree-mac/compare/v1.3.0...v1.3.1) (2026-12-17)

### Bug Fixes

* **deps:** bump github.com/apple/swift-nio from 2.95.0 to 2.106.1 ([#28](https://github.com/Diaszano/handsfree-mac/issues/28)) ([b93bfe9](https://github.com/Diaszano/handsfree-mac/commit/b93bfe98a7521c470d5a230e1e04bbab9892f06c))

## [1.3.0](https://github.com/Diaszano/handsfree-mac/compare/v1.2.0...v1.3.0) (2026-12-16)


### Added

* element refs and accessibility-first click ([#23](https://github.com/Diaszano/handsfree-mac/issues/23)) ([c038ffa](https://github.com/Diaszano/handsfree-mac/commit/c038ffaeebe07999364dac164d3ad1cc42de6652))
* menu by path, Electron apps and permission messages ([#25](https://github.com/Diaszano/handsfree-mac/issues/25)) ([194afc0](https://github.com/Diaszano/handsfree-mac/commit/194afc0bf6a5243bfee425e4efbc5ae74e54e327))
* read the accessibility tree in the server, with element state ([#22](https://github.com/Diaszano/handsfree-mac/issues/22)) ([645d226](https://github.com/Diaszano/handsfree-mac/commit/645d226383664c22a96ca9bd0381e635724a948d))
* window actions and clipboard tools ([#26](https://github.com/Diaszano/handsfree-mac/issues/26)) ([c29e22b](https://github.com/Diaszano/handsfree-mac/commit/c29e22b8e8af5ac7246fad4bd605ccc14ee3d984))

## [1.2.0](https://github.com/Diaszano/handsfree-mac/compare/v1.1.1...v1.2.0) (2026-12-16)


### Added

* faster typing, waits, and list, drag and hover tools ([#19](https://github.com/Diaszano/handsfree-mac/issues/19)) ([8061898](https://github.com/Diaszano/handsfree-mac/commit/80618985ef80d29975eff5b78cc664355b226188))


### Fixed

* audit corrections for input, logging and app targeting ([#18](https://github.com/Diaszano/handsfree-mac/issues/18)) ([8cc18ea](https://github.com/Diaszano/handsfree-mac/commit/8cc18ea0df20075aa0e4170295e480f2d542fac5))

## [1.1.1](https://github.com/Diaszano/handsfree-mac/compare/v1.1.0...v1.1.1) (2026-12-13)


### Fixed

* **ci:** handle stale GitHub App token lint metadata ([#15](https://github.com/Diaszano/handsfree-mac/issues/15)) ([6d5b6bf](https://github.com/Diaszano/handsfree-mac/commit/6d5b6bf4f25383f706f37a7a87ba03083c6e327d))

## [1.1.0](https://github.com/Diaszano/handsfree-mac/compare/v1.0.1...v1.1.0) (2026-12-06)


### Added

* cut tokens and latency of tool responses ([#11](https://github.com/Diaszano/handsfree-mac/issues/11)) ([7914dce](https://github.com/Diaszano/handsfree-mac/commit/7914dcea0dce0f0e1adfd678fca4eed9721c0f96))
* slimmer schemas, faster diffs and client setup docs ([#12](https://github.com/Diaszano/handsfree-mac/issues/12)) ([6ca19be](https://github.com/Diaszano/handsfree-mac/commit/6ca19be91278bacfb36561f49bb3c989c096bf56))

## [1.0.1](https://github.com/Diaszano/handsfree-mac/compare/v1.0.0...v1.0.1) (2026-12-03)


### Fixed

* make action execution safer ([#9](https://github.com/Diaszano/handsfree-mac/issues/9)) ([7889a7e](https://github.com/Diaszano/handsfree-mac/commit/7889a7e91db55201c25e9c064ef2e525b4110dd3))

## [1.0.0](https://github.com/Diaszano/handsfree-mac/compare/v0.1.20...v1.0.0) (2026-12-02)


### ⚠ BREAKING CHANGES

* the server, binary, formula and tool names changed (macos-use_* -> handsfree_*). MCP client configurations must be updated.

### Changed

* rename project to handsfree-mac ([#6](https://github.com/Diaszano/handsfree-mac/issues/6)) ([e81c30f](https://github.com/Diaszano/handsfree-mac/commit/e81c30f14d2f11e657af0008df596b64cbbea001))

## [0.1.20](https://github.com/Diaszano/mcp-server-macos-use/compare/v0.1.19...v0.1.20) (2026-11-26)


### Fixed

* **ci:** skip release PR auto-merge when no PR was created ([#4](https://github.com/Diaszano/mcp-server-macos-use/issues/4)) ([e031730](https://github.com/Diaszano/mcp-server-macos-use/commit/e03173005e6ba6becc5bf05d2be431602b1b476f))

## [0.1.19](https://github.com/Diaszano/mcp-server-macos-use/compare/v0.1.18...v0.1.19) (2026-11-26)


### Fixed

* address audit findings ([0ed8f4a](https://github.com/Diaszano/mcp-server-macos-use/commit/0ed8f4acd5a243dcb0d14389c927a0bab914653e))
* capture frontmost app before restoring focus ([94ac5f6](https://github.com/Diaszano/mcp-server-macos-use/commit/94ac5f6a7b7f8a836884f17ec292694a24628c38))
* harden output dir checks and clean up review minors ([8d126ee](https://github.com/Diaszano/mcp-server-macos-use/commit/8d126eee04f276e612ef27a119544a022ae70523))
* hide input guard overlay when event tap creation fails ([9ffd5f5](https://github.com/Diaszano/mcp-server-macos-use/commit/9ffd5f5f345c1a08ca9b917c8e68e067090914ff))
* prefer exact and visible matches in element search ([db32d49](https://github.com/Diaszano/mcp-server-macos-use/commit/db32d4954f6e47d5f292771c63b17f887ae649e9))
* rank on-screen matches first and recheck scroll text ([04b89d4](https://github.com/Diaszano/mcp-server-macos-use/commit/04b89d4430b50c7148c8cf87272e1a36c65517ef))
* stop logging typed text and hardware keystrokes ([10dc9f7](https://github.com/Diaszano/mcp-server-macos-use/commit/10dc9f7ca4ba716cf3382bf7a1417b35f6cb3285))
* surface chained action errors in composed mode ([19cfd34](https://github.com/Diaszano/mcp-server-macos-use/commit/19cfd349e73f1bfc4b04e1263e81e20a51cd6357))
* write responses to a private per-user directory and prune old files ([e1c42cc](https://github.com/Diaszano/mcp-server-macos-use/commit/e1c42ccdd44ae3224602e73d4dc03cf4c520667d))


### Changed

* check cached element frame before tree search ([c2fe9f1](https://github.com/Diaszano/mcp-server-macos-use/commit/c2fe9f1bfff11526c0b25c1995a8c9bddb3c522e))
* share hit point parsing and app activation ([4e12158](https://github.com/Diaszano/mcp-server-macos-use/commit/4e1215834fe84f18adcf4e073dd213b039f805d4))
