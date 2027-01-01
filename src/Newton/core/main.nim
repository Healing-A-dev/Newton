import strutils, os, osproc, streams
import lexer, parser, codegen, ast, cli, errors, optimizer, lsp

var ERRNO: int = 0
proc getNewtonLibPath(): string =
  let localLib = getCurrentDir() / "src" / "Newton" / "lib" / "libnewton.o"
  if fileExists(localLib): return localLib
  return getHomeDir() / ".newton" / "lib" / "libnewton.o"

proc getNewtonWinLibPath(): string =
  let localLib = getCurrentDir() / "src" / "Newton" / "lib" / "libnewton.a"
  if fileExists(localLib): return localLib
  return getHomeDir() / ".newton" / "lib" / "libnewton.a"

proc getGvmDirPath(): string =
  let localGvm = getCurrentDir() / "toolchains" / "gvm"
  if fileExists(localGvm / "gvm"): return localGvm
  return getHomeDir() / ".newton" / "toolchains" / "gvm"

let
  SCRIPT_PATH: string = getHomeDir() / ".newton" / "bin" / "newton@core__script.component"
  NEWTON_LIB_PATH: string = getNewtonLibPath()
  NEWTON_WIN_LIB_PATH: string = getNewtonWinLibPath()
  GVM_DIR_PATH: string = getGvmDirPath()

proc parseOpcode(op: string): uint8 =
  var val = 0
  for c in op:
    val *= 36
    if c >= '0' and c <= '9': val += ord(c) - ord('0')
    elif c >= 'A' and c <= 'Z': val += ord(c) - ord('A') + 10
  return uint8(val)


proc serializeToBinary(filename: string, bytecode: seq[string]) =
  var strm = newFileStream(filename, fmWrite)
  defer: strm.close()

  strm.write("GVM")
  strm.write(2'u8)
  strm.write(uint32(bytecode.len))

  for instr in bytecode:
    let parts = instr.split(' ')
    let opcodeByte = parseOpcode(parts[0])
    strm.write(opcodeByte)

    for i in 1 .. 3:
      let arg = if i < parts.len: parts[i] else: "00"
      strm.write(uint8(arg.len))
      strm.write(arg)


proc stripFileExtension(FILE_NAME: string): string =
  if not FILE_NAME.contains('.'): return FILE_NAME
  let lastDot = FILE_NAME.rfind('.')
  let lastSlash = max(FILE_NAME.rfind('/'), FILE_NAME.rfind('\\'))
  if lastDot > lastSlash:
    return FILE_NAME[0 ..< lastDot]
  return FILE_NAME


proc readFileContent(path: string): string =
  try:
    return readFile(path)
  except IOError:
    echo "Error: Could not read file ", path
    quit(1)


proc main(INPUT_FILE, OUTPUT_FILE: string, e: STATES) =
  var update_argv = " Std_Base_newton_update_argv \"" & INPUT_FILE & "\"\n"
  if INPUT_FILE.endsWith(".nts") or e.isScript:
    quit(execCmd(SCRIPT_PATH & " " & INPUT_FILE & " " & commandLineParams().join(" ")))

  errors.currentCompilingFile = INPUT_FILE
  if e.noStdlib:
    update_argv = ""
  elif INPUT_FILE.startsWith("__@nout"):
    update_argv = "argc: (sizeof $argv)\n"
  let source = readFileContent(INPUT_FILE)
  let tokens = lex(source)
  let p = newParser(tokens)
  var astRoot = parseProgram(p)

  # std::Base Injection
  if not e.noStdlib:
    injectPrelude(astRoot.stmts)
    if update_argv != "":
      let updAst = parseProgram(newParser(lex(update_argv)))
      var insertIdx = astRoot.stmts.len
      for i, s in astRoot.stmts:
        if s != nil and s.kind == nkGlobalDecl and s.varName == "argv":
          insertIdx = i + 1
          break
      if insertIdx < astRoot.stmts.len:
        astRoot.stmts = astRoot.stmts[0 ..< insertIdx] & updAst.stmts & astRoot.stmts[insertIdx .. ^1]
      else:
        astRoot.stmts.add(updAst.stmts)

  # Whole-program DCE, constant folding, and static auto-unwrap elision
  if not e.noOpt:
    astRoot = optimize(astRoot)

  if astRoot.stmts.len == 0:
    echo  "Warning: AST is empty! Check your source file or parser logic."
  else:
    discard
  let bytecode = compile(astRoot)

  if ERRCOUNT > 0:
      echo "Compiliation Failed With <" & $ERRCOUNT & "> Errors"
      quit(1)

  if bytecode.len == 0:
    echo "ERROR: Codegen produced 0 instructions."
    echo "This usually means 'codegen.nim' switch case does not match 'ast.nim' node kinds."
  else:
    serializeToBinary(OUTPUT_FILE & ".gvt", bytecode)

when isMainModule:
  var data: STATES = parseArgs(commandLineParams())
  if data.State == "lsp":
    lsp.startServer()
    quit(0)

  if data.Output == "":
    data.Output = stripFileExtension(data.Input)

  # Compile file to bytecode
  main(data.Input, data.Output, data)

  # Building compiled file with gravity backend
  if data.Backend != "-b:gravity":
      if data.State != "run" and data.RunArguments.len > 0 and not data.Input.startsWith("__@nout"):
        echo "\e[1;31merror:\e[0m Arguments can only be passed with 'newton run' or the '-r, --run' flag."
        quit(1)
      if data.TargetOS[3..^1] != hostOS and data.TargetOS != hostOS:
        case data.TargetOS[3..^1]
        of "win64", "win32":
          ERRNO = execCmd(GVM_DIR_PATH & "/gvm " & data.State & " -i:" & data.Output & ".gvt -o:" & data.Output & " " & data.Intermidiates & " " & data.Backend & " " & data.Fallback & " -l:" & NEWTON_WIN_LIB_PATH & " " & data.LinkerFiles.join(" ") & " " & data.RunArguments.join(" ") & " "& data.Verbose & " "  & data.TargetOS & " " & data.ObjectOutput)
        of "darwin":
          echo "TODO: IMPLEMENT DARWIN (MACOS) SUPPORT"
          discard
        else:
          ERR("Unsupported platform <\e[1;31m" & data.TargetOS[3..^1] & "\e[0m\e[1m>", 0, "", "Supported platforms linux|win64, win32|darwin")
      else:
        ERRNO = execCmd(GVM_DIR_PATH & "/gvm " & data.State & " -i:" & data.Output & ".gvt -o:" & data.Output & " " & data.Intermidiates & " " & data.Backend & " " & data.Fallback & " -l:" & NEWTON_LIB_PATH & " " & data.LinkerFiles.join(" ") & " " & data.RunArguments.join(" ") & " " & data.Verbose & " " & data.ObjectOutput)
  else:
    echo "Genereated bytecode file <\e[96m" & data.Output & ".gvt\e[0m>"

  # Cleanup
  if data.Intermidiates == "":
    if fileExists(data.Output & ".gvt") and data.Backend != "-b:gravity":
      ERRNO.inc(execCmd("rm " & data.Output & ".gvt"))

  quit(ERRNO)
