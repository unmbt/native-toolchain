///|
#derive(Debug, Eq)
pub(all) enum Host {
  Windows
  Posix
}

///|
#derive(Debug, Eq)
pub struct Tool {
  name : String
  path : String
}

///|
#derive(Debug)
pub struct Toolchain {
  host : Host
  compiler : Tool?
  linker : Tool?
  archiver : Tool?
  symbol_tool : Tool?
  sdk : String?
  vcvars : String?
  diagnostics : Array[String]
}

///|
fn is_windows_host() -> Bool {
  @env.get_env_var("OS") == Some("Windows_NT")
}

///|
fn join_path(a : String, b : String) -> String {
  if a.has_suffix("/") || a.has_suffix("\\") {
    a + b
  } else {
    a + "/" + b
  }
}

///|
fn vcvars_script_name(arch : String) -> String {
  match arch {
    "x86" | "32" => "vcvars32.bat"
    "arm64" | "aarch64" => "vcvarsarm64.bat"
    "all" => "vcvarsall.bat"
    _ => "vcvars64.bat"
  }
}

///|
fn msvc_bin_subpath(arch : String) -> String {
  match arch {
    "x86" | "32" => "bin/Hostx64/x86"
    "arm64" | "aarch64" => "bin/Hostx64/arm64"
    _ => "bin/Hostx64/x64"
  }
}

///|
async fn run_vswhere(vswhere : String, require_vc_tools : Bool) -> String? {
  let args : Array[String] = ["-latest", "-products", "*"]
  if require_vc_tools {
    args.push("-requires")
    args.push("Microsoft.VisualStudio.Component.VC.Tools.x86.x64")
  }
  args.push("-property")
  args.push("installationPath")
  let res = @process.run(vswhere, args, stdout=Collect, stderr=Collect) catch {
    _ => return None
  }
  if res.exit_code != 0 {
    return None
  }
  let install_dir = res.stdout_text().trim().to_owned()
  if install_dir.length() > 0 {
    Some(install_dir)
  } else {
    None
  }
}

///|
async fn discover_vs_install_dir() -> String? {
  if @env.get_env_var("VSINSTALLDIR") is Some(dir) && dir.length() > 0 {
    if safe_exists(join_path(dir, "VC/Auxiliary/Build")) {
      return Some(dir)
    }
  }
  let pf86 = @env.get_env_var("ProgramFiles(x86)").unwrap_or(
    "C:/Program Files (x86)",
  )
  let pf = @env.get_env_var("ProgramFiles").unwrap_or("C:/Program Files")
  let vswhere_candidates = [
    join_path(pf86, "Microsoft Visual Studio/Installer/vswhere.exe"),
    join_path(pf, "Microsoft Visual Studio/Installer/vswhere.exe"),
  ]
  for vswhere in vswhere_candidates {
    if safe_exists(vswhere) {
      if run_vswhere(vswhere, true) is Some(dir) {
        return Some(dir)
      }
      if run_vswhere(vswhere, false) is Some(dir) {
        return Some(dir)
      }
    }
  }
  let years = ["2022", "18", "2019"]
  let editions = [
    "Community", "Professional", "Enterprise", "BuildTools", "Preview",
  ]
  for base in [pf, pf86] {
    for year in years {
      for edition in editions {
        let dir = join_path(
          base,
          "Microsoft Visual Studio/" + year + "/" + edition,
        )
        if safe_exists(join_path(dir, "VC/Auxiliary/Build")) {
          return Some(dir)
        }
      }
    }
  }
  None
}

///|
/// Discover the Visual Studio `vcvars*.bat` bootstrap script on Windows without
/// hardcoding machine-specific installation paths.
///
/// Lookup order:
/// 1. Explicit `MOON_MSVC_VCVARS` (or `VCVARS64` when `arch == "x64"`).
/// 2. Active `VCINSTALLDIR` / `VSINSTALLDIR` environment variables.
/// 3. `vswhere.exe` under `%ProgramFiles(x86)%` / `%ProgramFiles%`.
/// 4. Standard Visual Studio editions under `%ProgramFiles%` / `%ProgramFiles(x86)%`.
pub async fn find_vcvars(arch~ : String = "x64") -> String? {
  if !is_windows_host() {
    return None
  }
  if @env.get_env_var("MOON_MSVC_VCVARS") is Some(explicit) &&
    explicit.length() > 0 &&
    safe_exists(explicit) {
    return Some(safe_realpath(explicit))
  }
  if arch == "x64" {
    if @env.get_env_var("VCVARS64") is Some(explicit) &&
      explicit.length() > 0 &&
      safe_exists(explicit) {
      return Some(safe_realpath(explicit))
    }
  }
  let bat = vcvars_script_name(arch)
  if @env.get_env_var("VCINSTALLDIR") is Some(vc_dir) && vc_dir.length() > 0 {
    let cand = join_path(vc_dir, "Auxiliary/Build/" + bat)
    if safe_exists(cand) {
      return Some(safe_realpath(cand))
    }
  }
  if discover_vs_install_dir() is Some(vs_dir) {
    let cand = join_path(vs_dir, "VC/Auxiliary/Build/" + bat)
    if safe_exists(cand) {
      return Some(safe_realpath(cand))
    }
  }
  None
}

///|
fn parse_uint_or_neg(s : String) -> Int32 {
  if s.length() == 0 {
    return -1
  }
  let mut acc = 0
  for ch in s {
    let code = ch.to_int()
    if code < 48 || code > 57 {
      return -1
    }
    acc = acc * 10 + (code - 48)
  }
  acc
}

///|
fn compare_version_segments(a : String, b : String) -> Int32 {
  let parts_a : Array[String] = []
  for part in a.split(".") {
    parts_a.push(part.to_owned())
  }
  let parts_b : Array[String] = []
  for part in b.split(".") {
    parts_b.push(part.to_owned())
  }
  let len = if parts_a.length() > parts_b.length() {
    parts_a.length()
  } else {
    parts_b.length()
  }
  for i in 0..<len {
    let va = if i < parts_a.length() {
      parse_uint_or_neg(parts_a[i])
    } else {
      0
    }
    let vb = if i < parts_b.length() {
      parse_uint_or_neg(parts_b[i])
    } else {
      0
    }
    if va != vb {
      return va - vb
    }
  }
  a.compare(b)
}

///|
async fn discover_msvc_bin_dir(arch : String) -> String? {
  let subpath = msvc_bin_subpath(arch)
  if @env.get_env_var("VCToolsInstallDir") is Some(dir) && dir.length() > 0 {
    let bin = join_path(dir, subpath)
    if safe_exists(join_path(bin, "cl.exe")) {
      return Some(safe_realpath(bin))
    }
  }
  let vc_dirs : Array[String] = []
  if @env.get_env_var("VCINSTALLDIR") is Some(dir) && dir.length() > 0 {
    vc_dirs.push(dir)
  }
  if discover_vs_install_dir() is Some(vs_dir) {
    vc_dirs.push(join_path(vs_dir, "VC"))
  }
  for vc_dir in vc_dirs {
    let msvc_root = join_path(vc_dir, "Tools/MSVC")
    if !safe_exists(msvc_root) {
      continue
    }
    let entries = @fs.readdir(msvc_root) catch { _ => continue }
    let mut best_ver : String? = None
    let mut best_bin : String? = None
    for entry in entries {
      let bin = join_path(join_path(msvc_root, entry), subpath)
      if safe_exists(join_path(bin, "cl.exe")) {
        let take = match best_ver {
          None => true
          Some(prev) => compare_version_segments(entry, prev) > 0
        }
        if take {
          best_ver = Some(entry)
          best_bin = Some(safe_realpath(bin))
        }
      }
    }
    if best_bin is Some(bin) {
      return Some(bin)
    }
  }
  None
}

///|
async fn discover_windows_sdk() -> String? {
  if @env.get_env_var("WindowsSdkDir") is Some(dir) && dir.length() > 0 {
    return Some(dir)
  }
  let pf86 = @env.get_env_var("ProgramFiles(x86)").unwrap_or(
    "C:/Program Files (x86)",
  )
  let pf = @env.get_env_var("ProgramFiles").unwrap_or("C:/Program Files")
  for base in [pf86, pf] {
    let cand = join_path(base, "Windows Kits/10")
    if safe_exists(cand) {
      return Some(safe_realpath(cand))
    }
  }
  None
}

///|
/// Resolve the native tools used by HTTP, GUI, and Node-API builds.
///
/// Explicit MOON_CC, MOON_LINK, MOON_AR, and MOON_NM values are
/// authoritative. An explicit path that does not exist is reported as an
/// error rather than silently replaced by another compiler.
///
/// On Windows, when MSVC tools are not already on PATH, `discover` probes
/// Visual Studio via `VSINSTALLDIR` / `VCINSTALLDIR` / `vswhere.exe` so builds
/// work from plain PowerShell/cmd sessions without hardcoded install paths.
pub async fn discover(builder~ : String = "auto") -> Toolchain {
  let host = if is_windows_host() { Windows } else { Posix }
  let diagnostics : Array[String] = []
  let compiler_name = if builder == "auto" {
    if host is Windows {
      "cl"
    } else {
      "cc"
    }
  } else {
    builder
  }
  let msvc_fallback_dirs : Array[String] = []
  let vcvars = if host is Windows { find_vcvars() } else { None }
  if host is Windows && (builder == "auto" || builder == "cl") {
    if discover_msvc_bin_dir("x64") is Some(bin_dir) {
      msvc_fallback_dirs.push(bin_dir)
    }
  }
  let compiler = select_tool(
    "MOON_CC", compiler_name, host, msvc_fallback_dirs, diagnostics,
  )
  let linker = select_tool(
    "MOON_LINK",
    if host is Windows {
      "link"
    } else {
      compiler_name
    },
    host,
    msvc_fallback_dirs,
    diagnostics,
  )
  let archiver = select_tool(
    "MOON_AR",
    if host is Windows {
      "lib"
    } else {
      "ar"
    },
    host,
    msvc_fallback_dirs,
    diagnostics,
  )
  let symbol_tool = select_tool(
    "MOON_NM",
    if host is Windows {
      "dumpbin"
    } else {
      "nm"
    },
    host,
    msvc_fallback_dirs,
    diagnostics,
  )
  let sdk = match host {
    Windows => discover_windows_sdk()
    Posix => @env.get_env_var("SDKROOT")
  }
  { host, compiler, linker, archiver, symbol_tool, sdk, vcvars, diagnostics, }
}

///|
async fn select_tool(
  variable : String,
  default_name : String,
  host : Host,
  extra_dirs : Array[String],
  diagnostics : Array[String],
) -> Tool? {
  match @env.get_env_var(variable) {
    Some(explicit) =>
      if !safe_is_file(explicit) {
        diagnostics.push(
          variable + " points to a missing executable: " + explicit,
        )
        None
      } else {
        Some({ name: default_name, path: explicit, })
      }
    None => {
      let suffixes = if host is Windows { [".exe", ""] } else { [""] }
      let separator = if host is Windows { ";" } else { ":" }
      let path_value = @env.get_env_var("PATH").unwrap_or("")
      for directory in path_value.split(separator) {
        if directory.length() == 0 {
          continue
        }
        for suffix in suffixes {
          let candidate = join_path(directory.to_owned(), default_name + suffix)
          if safe_is_file(candidate) {
            return Some({ name: default_name, path: safe_realpath(candidate), })
          }
        }
      }
      for directory in extra_dirs {
        for suffix in suffixes {
          let candidate = join_path(directory, default_name + suffix)
          if safe_is_file(candidate) {
            return Some({ name: default_name, path: safe_realpath(candidate), })
          }
        }
      }
      diagnostics.push("tool not found on PATH: " + default_name)
      None
    }
  }
}

///|
async fn safe_is_file(path : String) -> Bool {
  let k = @fs.kind(path) catch { _ => return false }
  k is Regular
}

///|
async fn safe_exists(path : String) -> Bool {
  @fs.exists(path) catch {
    _ => false
  }
}

///|
async fn safe_realpath(path : String) -> String {
  @fs.realpath(path) catch {
    _ => path
  }
}

///|
pub fn Toolchain::is_usable(self : Toolchain) -> Bool {
  self.diagnostics.is_empty() &&
  self.compiler is Some(_) &&
  self.linker is Some(_)
}
