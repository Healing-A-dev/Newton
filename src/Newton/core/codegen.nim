import strutils, tables, sets, ast, errors, checks

# --- Custom Addressing Logic (Globals) ---
proc incAddr(T: var string, MAX: int = 122): string =
    var p0: int = T[0].ord()
    var p1: int = T[1].ord()
    if p0 == MAX and p1 == MAX: return T
    p1.inc()
    if p1 == 58: p1 = 65 elif p1 == 91: p1 = 97
    elif p1 == 123: p0.inc(); p1 = 48
    if p0 == 58: p0 = 65 elif p0 == 91: p0 = 97
    T[0] = p0.chr(); T[1] = p1.chr()
    return T

const CalleeRegs = ["r9", "r10", "r11", "r12", "r13"]

const IntReturningBuiltins = [
  "sizeof", "int", "__string_ord", "__math_xor", "__file_size",
  "__sys_time_now", "sys_argc", "sys_open", "sys_access", "sys_mkdir",
  "sys_unlink", "sys_exec", "proc_pid", "proc_fork", "proc_wait",
  "proc_wait_nohang", "__proc_wait_status", "__proc_sleep_ms", "__math_random"
].toHashSet()

type
  SymbolTable = Table[string, string]

  Compiler* = ref object
    output*: seq[string]
    locals: SymbolTable
    globals: SymbolTable
    localPtr: string
    globalPtr: string
    tempPtr: string
    labelPtr: int
    inFunction: bool
    inUserFunc: bool
    stackOffset: int
    regCursor: int
    freeTemps: seq[string]
    activeTemps: seq[string]
    tempCounter: int
    stringCounter: int
    stringPool: Table[string, string]
    varTypes: Table[string, string]
    loopStack: seq[string]
    currentFuncName: string
    currentFnArgs: seq[string]
    currentTcoLabel: string
    # Static int type inference tables (sound, whole-program)
    fnReturnsInt: Table[string, bool]
    paramIsInt: Table[string, seq[bool]]
    localIsInt: Table[string, Table[string, bool]]
    globalIsInt: Table[string, bool]
    funcArgNames: Table[string, seq[string]]

proc newCompiler*(): Compiler =
  new(result)
  result.output = @[]
  result.locals = initTable[string, string]()
  result.globals = initTable[string, string]()
  result.localPtr = "00"
  result.globalPtr = "00"
  result.tempPtr = "00"
  result.labelPtr = 500
  result.inFunction = false
  result.inUserFunc = false
  result.stackOffset = 0
  result.regCursor = 0
  result.freeTemps = @[]
  result.activeTemps = @[]
  result.tempCounter = 0
  result.stringCounter = 0
  result.stringPool = initTable[string, string]()
  result.varTypes = initTable[string, string]()
  result.loopStack = @[]
  result.fnReturnsInt = initTable[string, bool]()
  result.paramIsInt = initTable[string, seq[bool]]()
  result.localIsInt = initTable[string, Table[string, bool]]()
  result.globalIsInt = initTable[string, bool]()
  result.funcArgNames = initTable[string, seq[string]]()

# ==============================================================================
# Whole-Program Sound Static Int Inference
# ==============================================================================

proc analyzeIntTypes(c: Compiler, prog: AstNode) =
  if prog == nil or prog.kind != nkProgram: return

  var funcDefs = initTable[string, AstNode]()
  var funcDup = initHashSet[string]()
  var hasCaller = initHashSet[string]()
  var addrTaken = initHashSet[string]()
  var reassignedGlobals = initHashSet[string]()

  for s in prog.stmts:
    if s == nil: continue
    if s.kind == nkFunction:
      if funcDefs.hasKey(s.fnName): funcDup.incl(s.fnName)
      funcDefs[s.fnName] = s
      c.funcArgNames[s.fnName] = s.fnArgs
      # Only consider fnReturnsInt if the body visibly ends in nkReturn
      var endsWithRet = false
      if s.fnBody != nil and s.fnBody.kind == nkBlock and s.fnBody.blockStmts.len > 0:
        if s.fnBody.blockStmts[^1] != nil and s.fnBody.blockStmts[^1].kind == nkReturn:
          endsWithRet = true
      c.fnReturnsInt[s.fnName] = endsWithRet
      var pFlags = newSeq[bool](s.fnArgs.len)
      for i in 0 ..< pFlags.len: pFlags[i] = (not s.fnExpo)
      c.paramIsInt[s.fnName] = pFlags
      c.localIsInt[s.fnName] = initTable[string, bool]()
    elif s.kind == nkGlobalDecl:
      if s.varValue != nil and s.varValue.kind == nkLiteral and not s.varValue.isString:
        c.globalIsInt[s.varName] = true
      else:
        c.globalIsInt[s.varName] = false

  # Pre-scan callers, addr-taken functions, and reassigned globals
  proc preScan(n: AstNode, curFn: string) =
    if n == nil: return
    case n.kind
    of nkProgram:
      for s in n.stmts:
        if s != nil and s.kind == nkFunction: preScan(s.fnBody, s.fnName)
        else: preScan(s, "")
    of nkBlock:
      for s in n.blockStmts: preScan(s, curFn)
    of nkVarDecl, nkGlobalDecl:
      preScan(n.varValue, curFn)
    of nkAssignment:
      if c.globalIsInt.hasKey(n.varName):
        reassignedGlobals.incl(n.varName)
      preScan(n.varValue, curFn)
    of nkDestructDecl:
      preScan(n.destructVal, curFn)
    of nkVarRef:
      if funcDefs.hasKey(n.refName): addrTaken.incl(n.refName)
    of nkReturn:
      preScan(n.returnVal, curFn)
    of nkIf:
      preScan(n.condition, curFn); preScan(n.thenBranch, curFn); preScan(n.elseBranch, curFn)
    of nkWhile:
      preScan(n.whileCondition, curFn); preScan(n.whileBody, curFn)
    of nkLoop:
      for a in n.loopArgs: preScan(a, curFn)
      preScan(n.loopBody, curFn)
    of nkForeachFile:
      preScan(n.fileLoopTarget, curFn); preScan(n.fileLoopBody, curFn)
    of nkForeachMap:
      preScan(n.mapLoopTarget, curFn); preScan(n.mapLoopBody, curFn)
    of nkMatch:
      preScan(n.matchTarget, curFn)
      for b in n.matchBranches:
        preScan(b.branchCond, curFn); preScan(b.branchBody, curFn)
    of nkCall, nkCommand:
      if funcDefs.hasKey(n.callName): hasCaller.incl(n.callName)
      for a in n.callArgs: preScan(a, curFn)
    of nkCallDynamic:
      preScan(n.callTarget, curFn)
      for a in n.callArgs: preScan(a, curFn)
    of nkBinaryOp, nkInfix:
      preScan(n.left, curFn); preScan(n.right, curFn)
    of nkBracket:
      for ch in n.children: preScan(ch, curFn)
    of nkMapLit:
      for k in n.mapKeys: preScan(k, curFn)
      for v in n.mapValues: preScan(v, curFn)
    of nkMapGet:
      preScan(n.targetMap, curFn); preScan(n.targetKey, curFn)
    of nkDel:
      preScan(n.delMap, curFn); preScan(n.delKey, curFn)
    else: discard

  preScan(prog, "")
  for gn in reassignedGlobals:
    c.globalIsInt[gn] = false
  for fnName in funcDefs.keys:
    if fnName in funcDup:
      c.fnReturnsInt[fnName] = false
    if fnName in addrTaken or fnName notin hasCaller:
      for i in 0 ..< c.paramIsInt[fnName].len:
        c.paramIsInt[fnName][i] = false

  proc evalIsInt(n: AstNode, curFn: string): bool =
    if n == nil: return false
    case n.kind
    of nkLiteral: return not n.isString
    of nkFloatLit, nkMapLit, nkBracket, nkInfix, nkInput, nkMapGet, nkCallDynamic:
      return false
    of nkBinaryOp:
      if n.op in ["<", ">", "<=", ">=", "==", "!=", "and", "or", "not", "%", ">>", "shl", "^"]:
        return true
      if n.op in ["+", "-", "*"]:
        return evalIsInt(n.left, curFn) and evalIsInt(n.right, curFn)
      return false
    of nkCall, nkCommand:
      if n.callName in IntReturningBuiltins: return true
      if c.fnReturnsInt.hasKey(n.callName): return c.fnReturnsInt[n.callName]
      return false
    of nkVarRef:
      if curFn.len > 0 and c.funcArgNames.hasKey(curFn):
        if c.localIsInt[curFn].hasKey(n.refName):
          return c.localIsInt[curFn][n.refName]
        for idx, pname in c.funcArgNames[curFn]:
          if pname == n.refName:
            return c.paramIsInt[curFn][idx]
      if c.globalIsInt.hasKey(n.refName):
        return c.globalIsInt[n.refName]
      return false
    else:
      return false

  proc narrowStmt(n: AstNode, curFn: string, changed: var bool) =
    if n == nil: return
    case n.kind
    of nkProgram:
      for s in n.stmts:
        if s != nil and s.kind == nkFunction: narrowStmt(s.fnBody, s.fnName, changed)
        else: narrowStmt(s, "", changed)
    of nkBlock:
      for s in n.blockStmts: narrowStmt(s, curFn, changed)
    of nkVarDecl:
      narrowStmt(n.varValue, curFn, changed)
      if curFn.len > 0:
        let rhsInt = evalIsInt(n.varValue, curFn)
        if not c.localIsInt[curFn].hasKey(n.varName):
          c.localIsInt[curFn][n.varName] = rhsInt
          changed = true
        elif c.localIsInt[curFn][n.varName] and not rhsInt:
          c.localIsInt[curFn][n.varName] = false
          changed = true
    of nkGlobalDecl:
      narrowStmt(n.varValue, curFn, changed)
    of nkAssignment:
      narrowStmt(n.varValue, curFn, changed)
      let rhsInt = evalIsInt(n.varValue, curFn)
      if not rhsInt and curFn.len > 0:
        if c.localIsInt[curFn].hasKey(n.varName):
          if c.localIsInt[curFn][n.varName]:
            c.localIsInt[curFn][n.varName] = false
            changed = true
        elif c.funcArgNames.hasKey(curFn):
          for idx, pname in c.funcArgNames[curFn]:
            if pname == n.varName and c.paramIsInt[curFn][idx]:
              c.paramIsInt[curFn][idx] = false
              changed = true
    of nkDestructDecl:
      narrowStmt(n.destructVal, curFn, changed)
      if curFn.len > 0:
        for nm in n.destructNames:
          if not c.localIsInt[curFn].hasKey(nm) or c.localIsInt[curFn][nm]:
            c.localIsInt[curFn][nm] = false
            changed = true
    of nkReturn:
      narrowStmt(n.returnVal, curFn, changed)
      if curFn.len > 0 and c.fnReturnsInt.getOrDefault(curFn, false):
        if not evalIsInt(n.returnVal, curFn):
          c.fnReturnsInt[curFn] = false
          changed = true
    of nkIf:
      narrowStmt(n.condition, curFn, changed)
      narrowStmt(n.thenBranch, curFn, changed)
      narrowStmt(n.elseBranch, curFn, changed)
    of nkWhile:
      narrowStmt(n.whileCondition, curFn, changed)
      narrowStmt(n.whileBody, curFn, changed)
    of nkLoop:
      if curFn.len > 0 and n.loopArgs.len >= 4 and n.loopArgs[0] != nil:
        let iterName = if n.loopArgs[0].kind == nkLiteral: n.loopArgs[0].strVal else: n.loopArgs[0].refName
        let iterInt = evalIsInt(n.loopArgs[1], curFn) and evalIsInt(n.loopArgs[3], curFn)
        if not c.localIsInt[curFn].hasKey(iterName):
          c.localIsInt[curFn][iterName] = iterInt
          changed = true
        elif c.localIsInt[curFn][iterName] and not iterInt:
          c.localIsInt[curFn][iterName] = false
          changed = true
      for a in n.loopArgs: narrowStmt(a, curFn, changed)
      narrowStmt(n.loopBody, curFn, changed)
    of nkForeachFile:
      if curFn.len > 0:
        if not c.localIsInt[curFn].hasKey(n.fileLoopVar) or c.localIsInt[curFn][n.fileLoopVar]:
          c.localIsInt[curFn][n.fileLoopVar] = false
          changed = true
      narrowStmt(n.fileLoopTarget, curFn, changed)
      narrowStmt(n.fileLoopBody, curFn, changed)
    of nkForeachMap:
      if curFn.len > 0:
        if n.mapLoopKey.len > 0 and (not c.localIsInt[curFn].hasKey(n.mapLoopKey) or c.localIsInt[curFn][n.mapLoopKey]):
          c.localIsInt[curFn][n.mapLoopKey] = false
          changed = true
        if n.mapLoopVal.len > 0 and (not c.localIsInt[curFn].hasKey(n.mapLoopVal) or c.localIsInt[curFn][n.mapLoopVal]):
          c.localIsInt[curFn][n.mapLoopVal] = false
          changed = true
      narrowStmt(n.mapLoopTarget, curFn, changed)
      narrowStmt(n.mapLoopBody, curFn, changed)
    of nkMatch:
      narrowStmt(n.matchTarget, curFn, changed)
      for b in n.matchBranches:
        narrowStmt(b.branchCond, curFn, changed)
        narrowStmt(b.branchBody, curFn, changed)
    of nkCall, nkCommand:
      for a in n.callArgs: narrowStmt(a, curFn, changed)
      if funcDefs.hasKey(n.callName):
        for i, a in n.callArgs:
          if i < c.paramIsInt[n.callName].len and c.paramIsInt[n.callName][i]:
            if not evalIsInt(a, curFn):
              c.paramIsInt[n.callName][i] = false
              changed = true
    of nkCallDynamic:
      narrowStmt(n.callTarget, curFn, changed)
      for a in n.callArgs: narrowStmt(a, curFn, changed)
    of nkBinaryOp, nkInfix:
      narrowStmt(n.left, curFn, changed)
      narrowStmt(n.right, curFn, changed)
    of nkBracket:
      for ch in n.children: narrowStmt(ch, curFn, changed)
    of nkMapLit:
      for k in n.mapKeys: narrowStmt(k, curFn, changed)
      for v in n.mapValues: narrowStmt(v, curFn, changed)
    of nkMapGet:
      narrowStmt(n.targetMap, curFn, changed)
      narrowStmt(n.targetKey, curFn, changed)
    of nkDel:
      narrowStmt(n.delMap, curFn, changed)
      narrowStmt(n.delKey, curFn, changed)
    else: discard

  for iter in 0 ..< 12:
    var changed = false
    narrowStmt(prog, "", changed)
    if not changed: break

proc isIntExpr(c: Compiler, n: AstNode): bool =
  if n == nil: return false
  case n.kind
  of nkLiteral: return not n.isString
  of nkFloatLit, nkMapLit, nkBracket, nkInfix, nkInput, nkMapGet, nkCallDynamic:
    return false
  of nkBinaryOp:
    if n.op in ["<", ">", "<=", ">=", "==", "!=", "and", "or", "not", "%", ">>", "shl", "^"]:
      return true
    if n.op in ["+", "-", "*"]:
      return c.isIntExpr(n.left) and c.isIntExpr(n.right)
    return false
  of nkCall, nkCommand:
    if n.callName in IntReturningBuiltins: return true
    if c.fnReturnsInt.hasKey(n.callName): return c.fnReturnsInt[n.callName]
    return false
  of nkVarRef:
    if c.inUserFunc and c.currentFuncName.len > 0:
      if c.localIsInt.hasKey(c.currentFuncName) and c.localIsInt[c.currentFuncName].hasKey(n.refName):
        return c.localIsInt[c.currentFuncName][n.refName]
      if c.funcArgNames.hasKey(c.currentFuncName):
        for idx, pname in c.funcArgNames[c.currentFuncName]:
          if pname == n.refName:
            return c.paramIsInt[c.currentFuncName][idx]
    if c.globalIsInt.hasKey(n.refName):
      return c.globalIsInt[n.refName]
    return false
  else:
    return false

# ==============================================================================
# Helper Methods & V2 Register / Recycled-Temp Allocation
# ==============================================================================

proc emit(c: Compiler, op, arg0, arg1, arg2: string) =
  let a0 = if arg0.len > 0: arg0 else: "00"
  let a1 = if arg1.len > 0: arg1 else: "00"
  let a2 = if arg2.len > 0: arg2 else: "00"
  c.output.add("$# $# $# $#" % [op, a0, a1, a2])

proc newLabel(c: Compiler): string =
  result = "L" & $c.labelPtr
  c.labelPtr.inc

proc toHexStr(s: string): string =
  result = ""
  for ch in s:
    result.add(toHex(ord(ch), 2))

proc unescape(s: string): string =
  result = ""
  var i = 0
  while i < s.len:
    if s[i] == '\\' and i + 1 < s.len:
      case s[i+1]
      of 'n': result.add('\L')
      of 't': result.add('\t')
      of 'r': result.add('\r')
      of '"': result.add('"')
      of '\\': result.add('\\')
      of '0': result.add('\0')
      of 'x':
        if i + 3 < s.len:
          let hexStr = s[i+2 .. i+3]
          try:
            let charCode = parseHexInt(hexStr)
            result.add(chr(charCode))
            i += 2
          except ValueError:
            result.add('x')
        else:
          result.add('x')
      else:
        result.add(s[i])
        result.add(s[i+1])
      i += 2
    else:
      result.add(s[i])
      i.inc

proc allocVar(c: Compiler): string =
  if c.inUserFunc and c.regCursor < CalleeRegs.len:
    result = CalleeRegs[c.regCursor]
    c.regCursor.inc()
    return result
  if c.inFunction:
    c.stackOffset -= 8
    return "$" & $c.stackOffset & "(%rbp)"
  else:
    return "$" & incAddr(c.localPtr)

proc emitLabel(c: Compiler, label: string) =
  c.emit("0J", "[$#]" % label, "00", "00")

proc allocLabel(c: Compiler): string =
  c.newLabel()

proc allocTemp(c: Compiler): string =
  if c.inFunction:
    var slot: string
    if c.freeTemps.len > 0:
      slot = c.freeTemps.pop()
    else:
      c.stackOffset -= 8
      slot = $c.stackOffset & "(%rbp)"
    c.activeTemps.add(slot)
    return slot
  else:
    return "%" & incAddr(c.tempPtr)

proc releaseTempsTo(c: Compiler, mark: int) =
  while c.activeTemps.len > mark:
    c.freeTemps.add(c.activeTemps.pop())

proc isVReg(val: string): bool =
  val.len >= 2 and val.len <= 3 and val[0] == 'r' and val[1] in Digits

proc ensureLocation(c: Compiler, val: string): string =
  if val.startsWith("$") or val.startsWith("@") or val.startsWith("%") or
     val.startsWith("[") or val.endsWith("(%rbp)") or isVReg(val):
    return val

  let tempLoc = c.allocTemp()
  var safeVal = val
  if val.startsWith("\""): safeVal = "[$#]" % val.replace("\"", "")
  else:
    if val.len > 2: safeVal = "[$#]" % val
    else: safeVal = val

  c.emit("40", tempLoc, safeVal, "00")
  return tempLoc

proc internString(c: Compiler, rawText: string): string =
  if c.stringPool.hasKey(rawText):
    return "$" & c.stringPool[rawText]
  let label = "str_" & $c.stringCounter
  c.stringCounter.inc()
  c.stringPool[rawText] = label
  let hexStr = toHexStr(rawText)
  c.emit("1E", label, "[" & hexStr & "]", "00")
  return "$" & label

proc isLeafExpr(n: AstNode): bool =
  n != nil and n.kind in {nkLiteral, nkVarRef}

proc gen(c: Compiler, node: AstNode): string

proc genStmt(c: Compiler, stmt: AstNode) =
  let mark = c.activeTemps.len
  discard c.gen(stmt)
  c.releaseTempsTo(mark)

proc genBranchIfFalse(c: Compiler, cond: AstNode, targetLabel: string) =
  if cond != nil and cond.kind == nkBinaryOp and
     c.isIntExpr(cond.left) and c.isIntExpr(cond.right):
    if cond.op in ["<", ">"]:
      let lLoc = c.gen(cond.left)
      let rLoc = c.gen(cond.right)
      let op = if cond.op == "<": "0M" else: "0N"
      c.emit(op, lLoc, rLoc, "r0")
      c.emit("0P", "r0", targetLabel, "00")
      return
    elif cond.op == "<=" and cond.right.kind == nkLiteral and not cond.right.isString:
      try:
        let k = parseInt(cond.right.strVal)
        let lLoc = c.gen(cond.left)
        let taggedKPlus1 = ((k + 1) shl 1) or 1
        c.emit("0M", lLoc, "$" & $taggedKPlus1, "r0")
        c.emit("0P", "r0", targetLabel, "00")
        return
      except: discard
    elif cond.op == ">=" and cond.right.kind == nkLiteral and not cond.right.isString:
      try:
        let k = parseInt(cond.right.strVal)
        let lLoc = c.gen(cond.left)
        let taggedKMinus1 = ((k - 1) shl 1) or 1
        c.emit("0N", lLoc, "$" & $taggedKMinus1, "r0")
        c.emit("0P", "r0", targetLabel, "00")
        return
      except: discard
  let condRaw = c.gen(cond)
  let condLoc = c.ensureLocation(condRaw)
  c.emit("0P", condLoc, targetLabel, "00")

proc emitPushArg(c: Compiler, arg: AstNode) =
  # Fast path for simple leaf int binary ops (e.g., fib($n - 1)) -> zero temp slot!
  if arg != nil and arg.kind == nkBinaryOp and arg.op in ["+", "-", "*"] and
     isLeafExpr(arg.left) and isLeafExpr(arg.right) and
     c.isIntExpr(arg.left) and c.isIntExpr(arg.right):
    let lLoc = c.gen(arg.left)
    let rLoc = c.gen(arg.right)
    let op = if arg.op == "+": "05" elif arg.op == "-": "06" else: "07"
    c.emit(op, lLoc, rLoc, "r0")
    c.emit("1A", "r0", "00", "00")
    return
  let val = c.gen(arg)
  c.emit("1A", val, "00", "00")

proc tryEmitDirectIntAssign(c: Compiler, varName, addrStr: string, rhs: AstNode): bool =
  if rhs == nil or rhs.kind != nkBinaryOp: return false
  if rhs.op notin ["+", "-", "*"]: return false
  if not (c.isIntExpr(rhs.left) and c.isIntExpr(rhs.right)): return false

  # Check INC / DEC: x = x + 1, x = 1 + x, x = x - 1
  if rhs.op == "+":
    if rhs.left.kind == nkVarRef and rhs.left.refName == varName and
       rhs.right.kind == nkLiteral and not rhs.right.isString and rhs.right.strVal == "1":
      c.emit("0E", addrStr, "00", "00")
      return true
    if rhs.right.kind == nkVarRef and rhs.right.refName == varName and
       rhs.left.kind == nkLiteral and not rhs.left.isString and rhs.left.strVal == "1":
      c.emit("0E", addrStr, "00", "00")
      return true
  elif rhs.op == "-":
    if rhs.left.kind == nkVarRef and rhs.left.refName == varName and
       rhs.right.kind == nkLiteral and not rhs.right.isString and rhs.right.strVal == "1":
      c.emit("0F", addrStr, "00", "00")
      return true

  let lLoc = c.gen(rhs.left)
  let rLoc = c.gen(rhs.right)
  let op = if rhs.op == "+": "05" elif rhs.op == "-": "06" else: "07"
  c.emit(op, lLoc, rLoc, addrStr)
  return true

# ==============================================================================
# Code Generation
# ==============================================================================

proc gen(c: Compiler, node: AstNode): string =
  case node.kind

  of nkProgram:
        # --- Header & Entry Jump ---
        c.emit("0H", "$00", "3843", "00")
        c.emit("0H", "@00", "3843", "00")
        c.emit("0H", "%00", "3843", "00")
        c.emit("0J", "[ENTRY]", "00", "00")

        let mainLabel = c.newLabel()
        c.emit("0B", "[$#]" % mainLabel, "00", "00")

        # --- PASS 0: Register Globals ---
        for stmt in node.stmts:
          if stmt.kind == nkGlobalDecl:
            if not c.globals.hasKey(stmt.varName):
              let nextAddr = incAddr(c.globalPtr)
              let addrStr = "@" & nextAddr
              c.globals[stmt.varName] = addrStr
              c.emit("03", addrStr, "0", "00")

              var vType = "int"
              if stmt.varValue.kind == nkLiteral and stmt.varValue.isString:
                vType = "string"
              c.varTypes[stmt.varName] = vType

        proc registerAstFunctions(stmtsList: seq[AstNode]) =
          for s in stmtsList:
            if s.kind == nkFunction:
              checks.registerFunction(s.fnName, s.fnArgs.len)
            elif s.kind == nkBlock:
              registerAstFunctions(s.blockStmts)

        registerAstFunctions(node.stmts)

        proc extractFunctions(stmtsList: seq[AstNode]) =
          for s in stmtsList:
            if s.kind == nkFunction:
              if not s.isPrecompiled:
                discard c.gen(s)
            elif s.kind == nkBlock:
              extractFunctions(s.blockStmts)

        extractFunctions(node.stmts)

        c.emitLabel(mainLabel)

        c.emit("1A", "%rbp", "00", "00")    # PUSH %rbp
        c.emit("0A", "%rsp", "%rbp", "00")  # MOV %rbp, %rsp
        c.emit("03", "%sp", "0", "00")      # Dummy alloc

        c.inFunction = true
        c.inUserFunc = false
        c.stackOffset = 0
        c.freeTemps.setLen(0)
        c.activeTemps.setLen(0)

        let mainPrologueIdx = c.output.len
        c.emit("41", "_NULL", "00", "00") # Placeholder

        for stmt in node.stmts:
          if stmt.kind != nkFunction:
            c.genStmt(stmt)

        var mainStackNeeded = -c.stackOffset
        mainStackNeeded = (mainStackNeeded + 15) and not 15
        if mainStackNeeded == 0: mainStackNeeded = 16
        c.output[mainPrologueIdx] = "41 $# 00 00" % $mainStackNeeded

        c.emit("0A", "%rbp", "%rsp", "00")
        c.emit("40", "r1", "0", "00")
        c.emit("0L", "0", "00", "00") # EXIT
        c.emit("0I", "$00", "00", "00")
        c.emit("0I", "@00", "00", "00")
        c.emit("0I", "%00", "00", "00")
        return ""

  of nkVarDecl:
    var vType = "int"
    if node.varValue.kind == nkLiteral and node.varValue.isString:
      vType = "string"
    elif node.varValue.kind == nkVarRef and c.varTypes.hasKey(node.varValue.refName):
      vType = c.varTypes[node.varValue.refName]
    c.varTypes[node.varName] = vType

    var addrStr = ""
    if c.locals.hasKey(node.varName):
      addrStr = c.locals[node.varName]
      if c.tryEmitDirectIntAssign(node.varName, addrStr, node.varValue):
        return addrStr
    else:
      addrStr = c.allocVar()
      c.locals[node.varName] = addrStr
      if not c.inFunction:
        c.emit("03", addrStr, "0", "00")
      if c.tryEmitDirectIntAssign(node.varName, addrStr, node.varValue):
        return addrStr

    let valLoc = c.gen(node.varValue)
    c.emit("40", addrStr, valLoc, "00")
    return addrStr

  of nkGlobalDecl:
    let valLoc = c.gen(node.varValue)
    var addrStr = ""
    var vType = "int"
    if node.varValue.kind == nkLiteral and node.varValue.isString: vType = "string"
    c.varTypes[node.varName] = vType

    if c.globals.hasKey(node.varName):
      addrStr = c.globals[node.varName]
      c.emit("40", addrStr, valLoc, "00")
    else:
      let nextAddr = incAddr(c.globalPtr)
      addrStr = "@" & nextAddr
      c.globals[node.varName] = addrStr
      c.emit("03", addrStr, "0", "00")
      c.emit("40", addrStr, valLoc, "00")
    return addrStr

  of nkVarRef:
    if c.locals.hasKey(node.refName):
      return c.locals[node.refName]
    elif c.globals.hasKey(node.refName):
      return c.globals[node.refName]
    else:
      return "$F_" & node.refName

  of nkLiteral:
    if node.isString:
      let realStr = unescape(node.strVal)
      if realStr.len > 120:
        var chunks: seq[string] = @[]
        var i = 0
        while i < realStr.len:
          let chunkSize = min(120, realStr.len - i)
          chunks.add(realStr[i ..< i + chunkSize])
          i += chunkSize

        var currentLoc = ""
        for idx, chunk in chunks:
          let chunkLoc = c.internString(chunk)
          if idx == 0:
            currentLoc = chunkLoc
          else:
            let dest = c.allocTemp()
            c.emit("2D", dest, currentLoc, chunkLoc)
            currentLoc = dest
        return currentLoc
      else:
        return c.internString(realStr)
    else:
      try:
        let iVal = parseInt(node.strVal)
        let taggedVal = (iVal shl 1) or 1
        return "$" & $taggedVal
      except:
        return node.strVal

  of nkCommand, nkCall:
    validateCall(node.callName, node.callArgs.len, node.line)
    if node.callName == "stdout":
      for arg in node.callArgs:
        let loc = c.gen(arg)
        var isString = false
        if arg.kind == nkLiteral and arg.isString: isString = true
        elif arg.kind == nkVarRef and c.varTypes.getOrDefault(arg.refName, "int") == "string": isString = true

        if isString: c.emit("1F", loc, "00", "00")
        else: c.emit("02", loc, "1", "00")
      return ""

    if node.callName == "break":
      if c.loopStack.len > 0:
        c.emit("0B", c.loopStack[^1], "00", "00")
      return ""

    if node.callName == "__sys_collection_delete":
      let colLoc = c.gen(node.callArgs[0])
      let keyLoc = c.gen(node.callArgs[1])
      let dest = c.allocTemp()
      c.emit("40", "r1", colLoc, "00")
      c.emit("40", "r2", keyLoc, "00")
      c.emit("1B", "collection_delete", "0", dest)
      return dest

    if node.callName == "__proc_sleep_ms":
      let msLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", msLoc, "00")
      c.emit("1B", "sys_sleep_ms", "0", dest)
      return dest

    if node.callName == "sizeof":
      let mapArg = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", mapArg, "00")
      c.emit("1B", "newton_sizeof", "0", dest)
      return dest

    if node.callName == "__math_random":
      let valLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", valLoc, "00")
      c.emit("1B", "runtime_random", "0", dest)
      return dest

    if node.callName == "string":
      let valLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("0O", dest, valLoc, "00")
      return dest

    if node.callName == "int":
      let valLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", valLoc, "00")
      c.emit("1B", "newton_to_int", "0", dest)
      return dest

    if node.callName == "float":
      let valLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", valLoc, "00")
      c.emit("1B", "runtime_to_float", "0", dest)
      return dest

    if node.callName == "proc_fork":
      let dest = c.allocTemp()
      c.emit("1B", "sys_fork", "00", dest)
      return dest

    if node.callName == "sys_access":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "sys_access", "0", dest)
      return dest

    if node.callName == "sys_mkdir":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "sys_mkdir", "0", dest)
      return dest

    if node.callName == "__string_ord":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "string_ord", "0", dest)
      return dest

    if node.callName == "__string_char":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "string_char", "0", dest)
      return dest

    if node.callName == "__math_xor":
      let leftLoc = c.gen(node.callArgs[0])
      let rightLoc = c.gen(node.callArgs[1])
      let dest = c.allocTemp()
      c.emit("40", "r1", leftLoc, "00")
      c.emit("40", "r2", rightLoc, "00")
      c.emit("1B", "runtime_xor", "0", dest)
      return dest

    if node.callName == "sys_unlink":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "sys_unlink", "0", dest)
      return dest

    if node.callName == "proc_pid":
      let dest = c.allocTemp()
      c.emit("1B", "sys_getpid", "00", dest)
      return dest

    if node.callName == "proc_wait":
      let dest = c.allocTemp()
      c.emit("1B", "sys_wait", "00", dest)
      return dest

    if node.callName == "proc_wait_nohang":
      let dest = c.allocTemp()
      c.emit("1B", "sys_wait_nohang", "00", dest)
      return dest

    if node.callName == "__proc_wait_status":
      let pidLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pidLoc, "00")
      c.emit("1B", "sys_wait_pid_status", "0", dest)
      return dest

    if node.callName == "__alloc_array":
      let sizeLoc = c.gen(node.callArgs[0])
      let tmp = c.allocTemp()
      c.emit("40", "r0", sizeLoc, "00")
      c.emit("1B", "alloc_flat_array", "0", tmp)
      return tmp

    if node.callName == "proc_sleep":
      let sec = c.gen(node.callArgs[0])
      c.emit("40", "r1", sec, "00")
      c.emit("1B", "sys_sleep", "00", "00")
      return ""

    if node.callName == "proc_exit":
      let code = c.gen(node.callArgs[0])
      c.emit("40", "r1", code, "00")
      c.emit("1B", "exit_program", "00", "00")
      return ""

    if node.callName == "set_index":
      let listLoc = c.gen(node.callArgs[0])
      let idxLoc = c.gen(node.callArgs[1])
      let valLoc = c.gen(node.callArgs[2])
      c.emit("40", "r1", listLoc, "00")
      c.emit("40", "r2", idxLoc, "00")
      c.emit("40", "r3", valLoc, "00")
      c.emit("1B", "collection_set", "0", "00")
      return ""

    if node.callName == "typeof":
      let valLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("0T", dest, valLoc, "00")
      return dest

    if node.callName == "sys_err":
      var rawSourceLine = "<source code unavailable>"
      try:
        let fileLines = readFile(currentCompilingFile).splitLines()
        if node.line > 0 and node.line <= fileLines.len:
          rawSourceLine = fileLines[node.line - 1].strip()
      except IOError:
        rawSourceLine = "<file not found during runtime>"

      let fileNode = AstNode(kind: nkLiteral, strVal: currentCompilingFile, isString: true)
      let codeNode = AstNode(kind: nkLiteral, strVal: rawSourceLine, isString: true)

      let codeLoc = c.gen(codeNode)
      let filenameLoc = c.gen(fileNode)
      let msgLoc = c.gen(node.callArgs[0])
      let lineNum = node.line
      let taggedLine = (lineNum shl 1) or 1
      let lineLoc = "$" & $taggedLine

      c.emit("40", "r1", filenameLoc, "00")
      c.emit("40", "r2", lineLoc, "00")
      c.emit("40", "r3", codeLoc, "00")
      c.emit("40", "r4", msgLoc, "00")
      c.emit("1B", "sys_log_err", "0", "00")
      return ""

    if node.callName == "sys_open":
      let dest = c.allocTemp()
      let path = c.gen(node.callArgs[0])
      let flags = c.gen(node.callArgs[1])
      c.emit("28", dest, path, flags)
      return dest

    if node.callName == "sys_free":
      let varLoc = c.gen(node.callArgs[0])
      c.emit("0I", varLoc, "00", "00")
      return

    if node.callName == "sys_write":
      let fd = c.gen(node.callArgs[0])
      let data = c.gen(node.callArgs[1])
      c.emit("29", fd, data, "00")
      return ""

    if node.callName == "sys_read":
      let dest = c.allocTemp()
      let fd = c.gen(node.callArgs[0])
      let len = c.gen(node.callArgs[1])
      c.emit("2A", dest, fd, len)
      return dest

    if node.callName == "sys_close":
      let fd = c.gen(node.callArgs[0])
      c.emit("2B", fd, "00", "00")
      return ""

    if node.callName == "net_create":
      let dest = c.allocTemp()
      c.emit("1B", "runtime_net_create", "0", dest)
      return dest

    if node.callName == "net_bind":
      let fd = c.gen(node.callArgs[0])
      let port = c.gen(node.callArgs[1])
      c.emit("40", "r1", fd, "00")
      c.emit("40", "r2", port, "00")
      c.emit("1B", "runtime_net_bind", "0", "00")
      return fd

    if node.callName == "net_listen":
      let fd = c.gen(node.callArgs[0])
      c.emit("40", "r1", fd, "00")
      c.emit("1B", "runtime_net_listen", "0", "00")
      return fd

    if node.callName == "net_accept":
      let serverFd = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", serverFd, "00")
      c.emit("1B", "runtime_net_accept", "0", dest)
      return dest

    if node.callName == "net_connect":
      let fd = c.gen(node.callArgs[0])
      let port = c.gen(node.callArgs[1])
      let ip = c.gen(node.callArgs[2])
      let dest = c.allocTemp()
      c.emit("40", "r1", fd, "00")
      c.emit("40", "r2", port, "00")
      c.emit("40", "r3", ip, "00")
      c.emit("1B", "runtime_net_connect", "0", dest)
      return dest

    if node.callName == "net_send":
      let fd = c.gen(node.callArgs[0])
      let data = c.gen(node.callArgs[1])
      c.emit("40", "r1", fd, "00")
      c.emit("40", "r2", data, "00")
      c.emit("1B", "runtime_net_send", "0", "00")
      return fd

    if node.callName == "net_close":
      let fd = c.gen(node.callArgs[0])
      c.emit("40", "r1", fd, "00")
      c.emit("1B", "runtime_net_close", "0", "00")
      return fd

    if node.callName == "net_recv":
      let fd = c.gen(node.callArgs[0])
      let size = c.gen(node.callArgs[1])
      let dest = c.allocTemp()
      c.emit("40", "r1", fd, "00")
      c.emit("40", "r2", size, "00")
      c.emit("1B", "runtime_net_recv", "0", dest)
      return dest

    if node.callName == "read_file":
      let pathLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", pathLoc, "00")
      c.emit("1B", "read_file", "0", dest)
      return dest

    if node.callName == "__file_write_bin":
      let fileLoc = c.gen(node.callArgs[0])
      let writeLoc = c.gen(node.callArgs[1])
      let dest = c.allocTemp()
      c.emit("40", "r1", fileLoc, "00")
      c.emit("40", "r2", writeLoc, "00")
      c.emit("1B", "sys_write_bytes", "0", dest)
      return dest

    if node.callName == "del_opcode":
      let mapLoc = c.gen(node.callArgs[0])
      let keyLoc = c.gen(node.callArgs[1])
      c.emit("04", mapLoc, keyLoc, "00")
      return ""

    if node.callName == "sys_exec":
      let cmdLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", cmdLoc, "00")
      c.emit("1B", "sys_exec", "0", dest)
      return dest

    if node.callName == "sys_argv":
      let indexLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", indexLoc, "00")
      c.emit("1B", "sys_argv", "0", dest)
      return dest

    if node.callName == "sys_argc":
      let blank = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", blank, "00")
      c.emit("1B", "sys_argc", "0", dest)
      return dest

    if node.callName == "__sys_getenv":
      let keyLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", keyLoc, "00")
      c.emit("1B", "sys_getenv", "0", dest)
      return dest

    if node.callName == "__sys_time_now":
      let dest = c.allocTemp()
      c.emit("1B", "sys_time_now", "0", dest)
      return dest

    if node.callName == "substring":
      var args = node.callArgs
      if args.len == 1 and args[0].kind == nkMapLit and args[0].isList:
        args = args[0].mapValues
      if args.len < 3:
        ERR("Function 'substring' requires 3 arguments (str, start, len), but got " & $args.len, node.line, "E010", "Usage: substring <str>, <start>, <len>")
      let strLoc = c.gen(args[0])
      let startLoc = c.gen(args[1])
      let lenLoc = c.gen(args[2])
      let dest = c.allocTemp()
      c.emit("40", "r1", strLoc, "00")
      c.emit("40", "r2", startLoc, "00")
      c.emit("40", "r3", lenLoc, "00")
      c.emit("1B", "string_substring", "0", dest)
      return dest

    if node.callName == "__file_size":
      let fdLoc = c.gen(node.callArgs[0])
      let dest = c.allocTemp()
      c.emit("40", "r1", fdLoc, "00")
      c.emit("1B", "sys_file_size", "0", dest)
      return dest

    if node.callName == "__net_sendfile":
      let outFd = c.gen(node.callArgs[0])
      let inFd = c.gen(node.callArgs[1])
      let countLoc = c.gen(node.callArgs[2])
      let dest = c.allocTemp()
      c.emit("40", "r1", outFd, "00")
      c.emit("40", "r2", inFd, "00")
      c.emit("40", "r3", countLoc, "00")
      c.emit("1B", "runtime_net_sendfile", "0", dest)
      return dest

    if node.callName.startsWith("#"):
      let c_symbol = node.callName[1..^1]
      let regs = @["r1", "r2", "r3", "r4", "r5", "r6"]
      var argLocs: seq[string] = @[]

      for i in 0 ..< min(node.callArgs.len, 6):
        argLocs.add(c.gen(node.callArgs[i]))

      for i in 0 ..< argLocs.len:
        c.emit("40", regs[i], argLocs[i], "00")

      let dest = c.allocTemp()
      c.emit("1I", c_symbol, "0", "00")
      c.emit("40", dest, "r0", "00")
      return dest

    if node.callName == "prints":
      for arg in node.callArgs:
        let loc = c.gen(arg)
        c.emit("1F", loc, "00", "00")
      return ""

    let funcName = node.callName
    if not checks.functionRegistry.hasKey(funcName):
      ERR("Attemp to call undefined function '" & funcName & "'. If this is a variable, prefix using '$'.", node.line, "E010", "Variables require the '$' prefix to be read.")

    checks.validateCall(funcName, node.callArgs.len, node.line)

    var argCount = 0
    for i in countdown(node.callArgs.len - 1, 0):
      c.emitPushArg(node.callArgs[i])
      argCount.inc()

    let dest = c.allocTemp()
    if not node.autoUnwrap:
      c.emit("1B", "[F_" & funcName & "]", $argCount, "00")
      let taggedLine = (node.line shl 1) or 1
      c.emit("40", "r1", "r0", "00")
      c.emit("40", "r2", "$" & $taggedLine, "00")
      c.emit("1B", "runtime_auto_unwrap", "0", dest)
    else:
      c.emit("1B", "[F_" & funcName & "]", $argCount, dest)
    return dest

  of nkFloatLit:
    let lbl = "FLT_" & $c.allocLabel()
    c.emit("3B", lbl, node.strVal, "00")
    let res = c.allocTemp()
    c.emit("3A", lbl, "xmm0", "00")
    c.emit("1B", "newton_box_float", "0", res)
    return res

  of nkCallDynamic:
    let funcPtrLoc = c.gen(node.callTarget)
    var argCount = 0
    for i in countdown(node.callArgs.len - 1, 0):
      c.emitPushArg(node.callArgs[i])
      argCount.inc()

    let dest = c.allocTemp()
    c.emit("1G", funcPtrLoc, $argCount, dest)
    if not node.autoUnwrap:
      let taggedLine = (node.line shl 1) or 1
      c.emit("40", "r1", dest, "00")
      c.emit("40", "r2", "$" & $taggedLine, "00")
      c.emit("1B", "runtime_auto_unwrap", "0", dest)
    return dest

  of nkBinaryOp:
    let leftLoc = c.gen(node.left)
    let rightLoc = c.gen(node.right)

    # Inline GVM V2 ops when both operands are statically proven ints!
    if node.op in ["+", "-", "*", "<", ">"] and
       c.isIntExpr(node.left) and c.isIntExpr(node.right):
      let res = c.allocTemp()
      case node.op
      of "+": c.emit("05", leftLoc, rightLoc, res)
      of "-": c.emit("06", leftLoc, rightLoc, res)
      of "*": c.emit("07", leftLoc, rightLoc, res)
      of "<": c.emit("0M", leftLoc, rightLoc, res)
      of ">": c.emit("0N", leftLoc, rightLoc, res)
      else: discard
      return res

    if node.op in ["+", "-", "*", "/", "%", ">>", "shl"]:
      let res = c.allocTemp()
      c.emit("40", "r1", leftLoc, "00")
      c.emit("40", "r2", rightLoc, "00")
      case node.op
      of "+": c.emit("1B", "runtime_add", "0", res)
      of "-": c.emit("1B", "runtime_sub", "0", res)
      of "*": c.emit("1B", "runtime_mul", "0", res)
      of "/": c.emit("1B", "runtime_div", "0", res)
      of "%": c.emit("1B", "runtime_mod", "0", res)
      of ">>": c.emit("1B", "runtime_shr", "0", res)
      of "shl": c.emit("1B", "runtime_shl", "0", res)
      else: discard
      return res

    if node.op in ["<", ">", "==", "!=", "<=", ">=", "and", "or", "not", "^"]:
      let res = c.allocTemp()
      c.emit("40", "r1", leftLoc, "00")
      c.emit("40", "r2", rightLoc, "00")
      case node.op
      of "<":   c.emit("1B", "runtime_lt", "0", res)
      of ">":   c.emit("1B", "runtime_gt", "0", res)
      of "==":  c.emit("1B", "runtime_eq", "0", res)
      of "!=":  c.emit("1B", "runtime_neq", "0", res)
      of "<=":  c.emit("1B", "runtime_le", "0", res)
      of ">=":  c.emit("1B", "runtime_ge", "0", res)
      of "and": c.emit("1B", "runtime_and", "0", res)
      of "or":  c.emit("1B", "runtime_or", "0", res)
      of "not": c.emit("1B", "runtime_not", "0", res)
      of "^":   c.emit("1B", "runtime_xor", "0", res)
      else: discard
      return res

  of nkInfix:
    if node.op == "<<":
      let leftLoc = c.gen(node.left)
      let rightLoc = c.gen(node.right)
      let dest = c.allocTemp()
      c.emit("2D", dest, leftLoc, rightLoc)
      return dest
    return ""

  of nkIf:
    let elseLabel = c.newLabel()
    let endLabel = c.newLabel()
    let condMark = c.activeTemps.len
    c.genBranchIfFalse(node.condition, elseLabel)
    c.releaseTempsTo(condMark)

    if node.thenBranch.kind == nkBlock:
      for stmt in node.thenBranch.blockStmts: c.genStmt(stmt)
    else: c.genStmt(node.thenBranch)

    if node.elseBranch != nil:
      c.emit("0B", "[$#]" % endLabel, "00", "00")
      c.emit("0J", "[$#]" % elseLabel, "00", "00")
      if node.elseBranch.kind == nkBlock:
        for stmt in node.elseBranch.blockStmts: c.genStmt(stmt)
      else: c.genStmt(node.elseBranch)
      c.emit("0J", "[$#]" % endLabel, "00", "00")
    else:
      c.emit("0J", "[$#]" % elseLabel, "00", "00")
    return ""

  of nkLoop:
    if node.loopType == "for":
      let iterName = node.loopArgs[0].strVal
      let startNode = node.loopArgs[1]
      let endNode = node.loopArgs[2]
      let stepNode = node.loopArgs[3]

      let iterLoc = if c.locals.hasKey(iterName): c.locals[iterName] else: c.allocVar()
      c.locals[iterName] = iterLoc

      let initMark = c.activeTemps.len
      let startLoc = c.gen(startNode)
      c.emit("40", iterLoc, c.ensureLocation(startLoc), "00")
      c.releaseTempsTo(initMark)

      let loopStart = c.newLabel()
      let loopEnd = c.newLabel()
      let iterIsInt = c.isIntExpr(AstNode(kind: nkVarRef, refName: iterName))
      let endIsInt = c.isIntExpr(endNode)
      let stepIsInt = c.isIntExpr(stepNode)

      c.emit("0J", loopStart, "00", "00")

      let condMark = c.activeTemps.len
      let endRaw = c.gen(endNode)
      let endLoc = c.ensureLocation(endRaw)
      if iterIsInt and endIsInt:
        c.emit("0M", iterLoc, endLoc, "r0")
        c.emit("0P", "r0", loopEnd, "00")
      else:
        c.emit("40", "r1", iterLoc, "00")
        c.emit("40", "r2", endLoc, "00")
        c.emit("1B", "runtime_lt", "0", "00")
        c.emit("0P", "r0", loopEnd, "00")
      c.releaseTempsTo(condMark)

      c.loopStack.add(loopEnd)
      if node.loopBody.kind == nkBlock:
        for stmt in node.loopBody.blockStmts: c.genStmt(stmt)
      else: c.genStmt(node.loopBody)
      discard c.loopStack.pop()

      let stepMark = c.activeTemps.len
      if iterIsInt and stepNode.kind == nkLiteral and not stepNode.isString and stepNode.strVal == "1":
        c.emit("0E", iterLoc, "00", "00")
      elif iterIsInt and stepNode.kind == nkLiteral and not stepNode.isString and stepNode.strVal == "-1":
        c.emit("0F", iterLoc, "00", "00")
      elif iterIsInt and stepIsInt:
        let stepRaw = c.gen(stepNode)
        c.emit("05", iterLoc, c.ensureLocation(stepRaw), iterLoc)
      else:
        let stepRaw = c.gen(stepNode)
        let stepLoc = c.ensureLocation(stepRaw)
        c.emit("40", "r1", iterLoc, "00")
        c.emit("40", "r2", stepLoc, "00")
        c.emit("1B", "runtime_add", "0", iterLoc)
      c.releaseTempsTo(stepMark)

      c.emit("0B", loopStart, "00", "00")
      c.emit("0J", loopEnd, "00", "00")
      return ""
    else: return ""

  of nkWhile:
    let loopStart = c.newLabel()
    let loopEnd = c.newLabel()
    c.emit("0J", loopStart, "00", "00")
    let condMark = c.activeTemps.len
    c.genBranchIfFalse(node.whileCondition, loopEnd)
    c.releaseTempsTo(condMark)

    c.loopStack.add(loopEnd)
    if node.whileBody.kind == nkBlock:
      for stmt in node.whileBody.blockStmts: c.genStmt(stmt)
    else: c.genStmt(node.whileBody)
    discard c.loopStack.pop()

    c.emit("0B", loopStart, "00", "00")
    c.emit("0J", loopEnd, "00", "00")
    return ""

  of nkFunction:
    if c.inFunction: return
    let skipLabel = c.newLabel()
    c.emit("0B", "[$#]" % skipLabel, "00", "00")

    let fnLabel = "F_" & node.fnName
    if node.fnExpo:
      c.emit("1H", "[$#]" % fnLabel, "00", "00")
    c.emit("0J", "[$#]" % fnLabel, "00", "00")

    let oldLocals = c.locals
    let oldStack = c.stackOffset
    let oldRegCursor = c.regCursor
    let oldFreeTemps = c.freeTemps
    let oldActiveTemps = c.activeTemps
    let oldInUserFunc = c.inUserFunc

    c.inFunction = true
    c.inUserFunc = true
    c.stackOffset = 0
    c.regCursor = 0
    c.freeTemps = @[]
    c.activeTemps = @[]
    registerFunction(node.fnName, node.fnArgs.len)
    c.currentFuncName = node.fnName
    c.currentFnArgs = node.fnArgs
    c.currentTcoLabel = c.newLabel()
    c.locals = initTable[string, string]()

    let fnPrologueIdx = c.output.len
    c.emit("41", "_NULL", "00", "00")

    for i, argName in node.fnArgs:
      let reg = c.allocVar()
      c.locals[argName] = reg
      c.emit("1D", reg, $i, "00")

    c.emitLabel(c.currentTcoLabel)

    discard c.gen(node.fnBody)

    if node.fnName == "main":
      c.emit("40", "r1", "0", "00")

    if c.output.len == 0 or not c.output[^1].startsWith("1C"):
      c.emit("1C", "00", "00", "00")

    var fnStackNeeded = -c.stackOffset
    fnStackNeeded = (fnStackNeeded + 15) and not 15
    c.output[fnPrologueIdx] = if fnStackNeeded > 0: "41 $# 00 00" % $fnStackNeeded else: "00 00 00 00"

    c.locals = oldLocals
    c.stackOffset = oldStack
    c.regCursor = oldRegCursor
    c.freeTemps = oldFreeTemps
    c.activeTemps = oldActiveTemps
    c.inUserFunc = oldInUserFunc
    c.inFunction = false
    c.currentFuncName = ""
    c.emit("0J", "[$#]" % skipLabel, "00", "00")
    return ""

  of nkReturn:
    if node.returnVal != nil:
      # Tail Call Optimization
      if (node.returnVal.kind == nkCall or node.returnVal.kind == nkCommand) and node.returnVal.callName == c.currentFuncName:
        var evaledArgs: seq[string] = @[]
        for i in 0 ..< node.returnVal.callArgs.len:
          let arg = node.returnVal.callArgs[i]
          let val = c.gen(arg)
          let tmp = c.allocTemp()
          c.emit("40", tmp, val, "00")
          evaledArgs.add(tmp)

        for i in 0 ..< node.returnVal.callArgs.len:
          if i < c.currentFnArgs.len:
            let argName = c.currentFnArgs[i]
            if c.locals.hasKey(argName):
              let argReg = c.locals[argName]
              c.emit("40", argReg, evaledArgs[i], "00")

        c.emit("0B", "[$#]" % c.currentTcoLabel, "00", "00")
        return ""

      # Direct inline return for int binary ops: return a + b -> ADD a, b, r0; RET 00
      if node.returnVal.kind == nkBinaryOp and node.returnVal.op in ["+", "-", "*"] and
         c.isIntExpr(node.returnVal.left) and c.isIntExpr(node.returnVal.right):
        let lLoc = c.gen(node.returnVal.left)
        let rNode = node.returnVal.right
        var rLoc = ""
        if rNode.kind in {nkCall, nkCommand} and rNode.autoUnwrap and c.funcArgNames.hasKey(rNode.callName):
          var argCount = 0
          for i in countdown(rNode.callArgs.len - 1, 0):
            c.emitPushArg(rNode.callArgs[i])
            argCount.inc()
          c.emit("1B", "[F_" & rNode.callName & "]", $argCount, "r0")
          rLoc = "r0"
        else:
          rLoc = c.gen(rNode)
        let op = if node.returnVal.op == "+": "05" elif node.returnVal.op == "-": "06" else: "07"
        c.emit(op, lLoc, rLoc, "r0")
        c.emit("1C", "00", "00", "00")
        return ""

      let retRaw = c.gen(node.returnVal)
      if retRaw == "r0":
        c.emit("1C", "00", "00", "00")
      else:
        c.emit("1C", retRaw, "00", "00")
    else:
      c.emit("1C", "00", "00", "00")
    return ""

  of nkForeachFile:
    let targetLoc = c.gen(node.fileLoopTarget)
    let fpReg = c.allocTemp()
    c.emit("40", "r1", targetLoc, "00")
    c.emit("1B", "newton_fopen", "0", fpReg)

    let startLabel = c.newLabel()
    let endLabel = c.newLabel()
    c.emitLabel(startLabel)

    let lineReg = c.allocTemp()
    c.emit("40", "r1", fpReg, "00")
    c.emit("1B", "newton_getline", "0", lineReg)
    c.emit("0P", lineReg, endLabel, "00")

    let varReg = if c.locals.hasKey(node.fileLoopVar): c.locals[node.fileLoopVar] else: c.allocVar()
    c.locals[node.fileLoopVar] = varReg
    c.emit("40", varReg, lineReg, "00")

    c.genStmt(node.fileLoopBody)
    c.emit("0B", "[$#]" % startLabel, "00", "00")

    c.emitLabel(endLabel)
    c.emit("40", "r1", fpReg, "00")
    c.emit("1B", "newton_fclose", "0", "00")
    return ""

  of nkForeachMap:
    let targetLoc = c.gen(node.mapLoopTarget)
    let lenReg = c.allocTemp()
    c.emit("40", "r1", targetLoc, "00")
    c.emit("1B", "newton_sizeof", "0", lenReg)

    # Index counter (tagged 0 = $1)
    let idxReg = c.allocTemp()
    c.emit("40", idxReg, "$1", "00")

    var keyVar = ""
    if node.mapLoopKey != "":
      keyVar = if c.locals.hasKey(node.mapLoopKey): c.locals[node.mapLoopKey] else: c.allocVar()
      c.locals[node.mapLoopKey] = keyVar

    let valVar = if c.locals.hasKey(node.mapLoopVal): c.locals[node.mapLoopVal] else: c.allocVar()
    c.locals[node.mapLoopVal] = valVar

    let startLabel = c.newLabel()
    let endLabel = c.newLabel()
    c.emitLabel(startLabel)

    # Inline bounds check: idx < len (both guaranteed ints!)
    c.emit("0M", idxReg, lenReg, "r0")
    c.emit("0P", "r0", endLabel, "00")

    if node.mapLoopKey != "":
      c.emit("40", "r1", targetLoc, "00")
      c.emit("40", "r2", idxReg, "00")
      c.emit("1B", "collection_get_key", "0", keyVar)

    c.emit("40", "r1", targetLoc, "00")
    c.emit("40", "r2", idxReg, "00")
    c.emit("1B", "collection_get", "0", valVar)

    c.loopStack.add(endLabel)
    c.genStmt(node.mapLoopBody)
    discard c.loopStack.pop()

    # Inline INC
    c.emit("0E", idxReg, "00", "00")
    c.emit("0B", "[$#]" % startLabel, "00", "00")
    c.emitLabel(endLabel)
    return ""

  of nkBlock:
    for stmt in node.blockStmts: c.genStmt(stmt)
    return ""

  of nkAssignment:
    var addrStr = ""
    if c.locals.hasKey(node.varName): addrStr = c.locals[node.varName]
    elif c.globals.hasKey(node.varName): addrStr = c.globals[node.varName]
    else: raise newException(ValueError, "Error: Reassignment to undefined variable '" & node.varName & "'")

    if c.tryEmitDirectIntAssign(node.varName, addrStr, node.varValue):
      return ""

    let valLoc = c.gen(node.varValue)
    c.emit("40", addrStr, valLoc, "00")
    return ""

  of nkInput:
    let dest = c.allocTemp()
    c.emit("01", dest, "00", "00")
    return dest

  of nkMapLit:
    let mapLoc = c.allocTemp()
    c.emit("20", mapLoc, "00", "00")

    if node.isList:
      var valLocs: seq[string] = @[]
      for valNode in node.mapValues:
        valLocs.add(c.gen(valNode))
      for i in countdown(valLocs.len - 1, 0):
        let taggedVal = (i shl 1) or 1
        c.emit("21", mapLoc, "$" & $taggedVal, valLocs[i])
    else:
      var keyLocs: seq[string] = @[]
      var valLocs: seq[string] = @[]
      for i in 0 ..< node.mapKeys.len:
        keyLocs.add(c.gen(node.mapKeys[i]))
        valLocs.add(c.gen(node.mapValues[i]))
      for i in countdown(keyLocs.len - 1, 0):
        c.emit("21", mapLoc, keyLocs[i], valLocs[i])
    return mapLoc

  of nkMapGet:
    let mapLoc = c.gen(node.targetMap)
    let keyLoc = c.gen(node.targetKey)
    let dest = c.allocTemp()
    c.emit("40", "r1", mapLoc, "00")
    c.emit("40", "r2", keyLoc, "00")
    c.emit("1B", "collection_get", "0", dest)
    return dest

  of nkDestructDecl:
    let valLoc = c.gen(node.destructVal)
    let destMap = c.allocTemp()
    c.emit("40", destMap, valLoc, "00")

    for i, name in node.destructNames:
      let reg = if c.locals.hasKey(name): c.locals[name] else: c.allocVar()
      c.locals[name] = reg
      c.emit("40", "r1", destMap, "00")
      let taggedIdx = (i shl 1) or 1
      c.emit("40", "r2", "$" & $taggedIdx, "00")
      c.emit("1B", "collection_get", "0", reg)
    return ""

  of nkMatch:
    let targetLoc = c.gen(node.matchTarget)
    let endLabel = c.newLabel()

    for branch in node.matchBranches:
      let nextLabel = c.newLabel()
      let condMark = c.activeTemps.len
      let condLoc = c.gen(branch.branchCond)
      c.emit("40", "r1", targetLoc, "00")
      c.emit("40", "r2", condLoc, "00")
      c.emit("1B", "runtime_eq", "0", "00")
      c.emit("0P", "r0", nextLabel, "00")
      c.releaseTempsTo(condMark)

      c.genStmt(branch.branchBody)
      c.emit("0B", "[$#]" % endLabel, "00", "00")
      c.emitLabel(nextLabel)

    c.emitLabel(endLabel)
    return ""

  of nkBracket:
    let arrLoc = c.allocTemp()
    let count = node.children.len
    let sizeBytes = (count * 8) + 64
    c.emit("40", "r1", "$" & $sizeBytes, "00")
    c.emit("1B", "new_array", "0", arrLoc)

    for i, child in node.children:
      let cMark = c.activeTemps.len
      let valLoc = c.gen(child)
      let taggedIdx = (i shl 1) or 1
      c.emit("40", "r1", arrLoc, "00")
      c.emit("40", "r2", "$" & $taggedIdx, "00")
      c.emit("40", "r3", valLoc, "00")
      c.emit("1B", "collection_set", "0", "00")
      c.releaseTempsTo(cMark)
    return arrLoc

  else:
    echo "[Codegen] Unhandled: ", node.kind
    return ""

proc compile*(node: AstNode): seq[string] =
  let c = newCompiler()
  c.analyzeIntTypes(node)
  discard c.gen(node)
  return c.output
