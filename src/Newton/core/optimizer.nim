import ast, strutils, math, tables, sets

# Forward declarations
proc optimizePass(node: AstNode, constFuncs: Table[string, AstNode]): AstNode

proc makeIntNode(val: int, line: int = 0): AstNode =
  AstNode(kind: nkLiteral, strVal: $val, isString: false, line: line)

proc makeNumNode(val: float, line: int = 0): AstNode =
  let rounded = val.round()
  if val == rounded and val >= float(low(int)) and val <= float(high(int)):
    AstNode(kind: nkLiteral, strVal: $(val.toInt()), isString: false, line: line)
  else:
    AstNode(kind: nkFloatLit, strVal: $val, isString: false, line: line)

proc isZero(node: AstNode): bool =
  if node == nil: return false
  if node.kind == nkLiteral and not node.isString:
    return node.strVal == "0"
  if node.kind == nkFloatLit:
    try: return parseFloat(node.strVal) == 0.0
    except: return false
  return false

proc isOne(node: AstNode): bool =
  if node == nil: return false
  if node.kind == nkLiteral and not node.isString:
    return node.strVal == "1"
  if node.kind == nkFloatLit:
    try: return parseFloat(node.strVal) == 1.0
    except: return false
  return false

proc isEmptyString(node: AstNode): bool =
  node != nil and node.kind == nkLiteral and node.isString and node.strVal == ""

proc isKnownString(node: AstNode): bool =
  if node == nil: return false
  case node.kind
  of nkLiteral: return node.isString
  of nkInfix: return node.op == "<<"
  of nkCall, nkCommand:
    return node.callName in ["string", "typeof", "substring", "__string_char"]
  else: return false

proc isPure(node: AstNode): bool =
  if node == nil: return true
  case node.kind:
  of nkLiteral, nkFloatLit, nkVarRef: return true
  of nkBinaryOp:
    if node.op in ["/", "%"]:
      if node.right == nil or node.right.kind notin {nkLiteral, nkFloatLit} or isZero(node.right):
        return false
    return isPure(node.left) and isPure(node.right)
  of nkInfix: return isPure(node.left) and isPure(node.right)
  of nkBracket:
    for c in node.children:
      if not isPure(c): return false
    return true
  of nkMapLit:
    for k in node.mapKeys:
      if not isPure(k): return false
    for v in node.mapValues:
      if not isPure(v): return false
    return true
  else: return false

proc isTerminatingStmt(node: AstNode): bool =
  if node == nil: return false
  if node.kind == nkReturn: return true
  if node.kind in {nkCommand, nkCall} and node.callName == "break": return true
  return false

# ==============================================================================
# Pass 1: Constant Function Collection & Folding + Intra-Function DCE
# ==============================================================================

proc collectConstFuncs(prog: AstNode): Table[string, AstNode] =
  result = initTable[string, AstNode]()
  var seen = initHashSet[string]()
  var dup = initHashSet[string]()
  if prog == nil or prog.kind != nkProgram: return
  for s in prog.stmts:
    if s != nil and s.kind == nkFunction:
      if s.fnName in seen:
        dup.incl(s.fnName)
      seen.incl(s.fnName)
  for s in prog.stmts:
    if s != nil and s.kind == nkFunction and not s.fnExpo and s.fnName notin dup:
      if s.fnBody != nil and s.fnBody.kind == nkBlock and s.fnBody.blockStmts.len == 1:
        let only = s.fnBody.blockStmts[0]
        if only != nil and only.kind == nkReturn and only.returnVal != nil and only.returnVal.kind == nkLiteral:
          result[s.fnName] = only.returnVal

proc collectLocalVarUsage(node: AstNode, reads: var HashSet[string], assigns: var HashSet[string]) =
  if node == nil: return
  case node.kind
  of nkProgram:
    for s in node.stmts: collectLocalVarUsage(s, reads, assigns)
  of nkBlock:
    for s in node.blockStmts: collectLocalVarUsage(s, reads, assigns)
  of nkFunction:
    collectLocalVarUsage(node.fnBody, reads, assigns)
  of nkVarDecl, nkGlobalDecl:
    collectLocalVarUsage(node.varValue, reads, assigns)
  of nkAssignment:
    assigns.incl(node.varName)
    collectLocalVarUsage(node.varValue, reads, assigns)
  of nkDestructDecl:
    collectLocalVarUsage(node.destructVal, reads, assigns)
  of nkVarRef:
    reads.incl(node.refName)
  of nkReturn:
    collectLocalVarUsage(node.returnVal, reads, assigns)
  of nkIf:
    collectLocalVarUsage(node.condition, reads, assigns)
    collectLocalVarUsage(node.thenBranch, reads, assigns)
    collectLocalVarUsage(node.elseBranch, reads, assigns)
  of nkWhile:
    collectLocalVarUsage(node.whileCondition, reads, assigns)
    collectLocalVarUsage(node.whileBody, reads, assigns)
  of nkLoop:
    for a in node.loopArgs: collectLocalVarUsage(a, reads, assigns)
    collectLocalVarUsage(node.loopBody, reads, assigns)
  of nkForeachFile:
    collectLocalVarUsage(node.fileLoopTarget, reads, assigns)
    collectLocalVarUsage(node.fileLoopBody, reads, assigns)
  of nkForeachMap:
    collectLocalVarUsage(node.mapLoopTarget, reads, assigns)
    collectLocalVarUsage(node.mapLoopBody, reads, assigns)
  of nkMatch:
    collectLocalVarUsage(node.matchTarget, reads, assigns)
    for b in node.matchBranches:
      collectLocalVarUsage(b.branchCond, reads, assigns)
      collectLocalVarUsage(b.branchBody, reads, assigns)
  of nkMatchBranch:
    collectLocalVarUsage(node.branchCond, reads, assigns)
    collectLocalVarUsage(node.branchBody, reads, assigns)
  of nkCall, nkCommand, nkCallDynamic:
    collectLocalVarUsage(node.callTarget, reads, assigns)
    for a in node.callArgs: collectLocalVarUsage(a, reads, assigns)
  of nkBinaryOp, nkInfix:
    collectLocalVarUsage(node.left, reads, assigns)
    collectLocalVarUsage(node.right, reads, assigns)
  of nkBracket:
    for c in node.children: collectLocalVarUsage(c, reads, assigns)
  of nkMapLit:
    for k in node.mapKeys: collectLocalVarUsage(k, reads, assigns)
    for v in node.mapValues: collectLocalVarUsage(v, reads, assigns)
  of nkMapGet:
    collectLocalVarUsage(node.targetMap, reads, assigns)
    collectLocalVarUsage(node.targetKey, reads, assigns)
  of nkDel:
    collectLocalVarUsage(node.delMap, reads, assigns)
    collectLocalVarUsage(node.delKey, reads, assigns)
  else: discard

proc pruneDeadLocals(node: AstNode, reads: HashSet[string], assigns: HashSet[string]) =
  if node == nil: return
  case node.kind
  of nkBlock:
    var kept: seq[AstNode] = @[]
    for s in node.blockStmts:
      if s == nil: continue
      if s.kind == nkVarDecl and s.varName notin reads and s.varName notin assigns and isPure(s.varValue):
        continue
      pruneDeadLocals(s, reads, assigns)
      kept.add(s)
    node.blockStmts = kept
  of nkIf:
    pruneDeadLocals(node.thenBranch, reads, assigns)
    pruneDeadLocals(node.elseBranch, reads, assigns)
  of nkWhile:
    pruneDeadLocals(node.whileBody, reads, assigns)
  of nkLoop:
    pruneDeadLocals(node.loopBody, reads, assigns)
  of nkForeachFile:
    pruneDeadLocals(node.fileLoopBody, reads, assigns)
  of nkForeachMap:
    pruneDeadLocals(node.mapLoopBody, reads, assigns)
  of nkMatch:
    for b in node.matchBranches:
      pruneDeadLocals(b.branchBody, reads, assigns)
  else: discard

proc optimizeBlockStmts(stmts: seq[AstNode], constFuncs: Table[string, AstNode]): seq[AstNode] =
  result = @[]
  for s in stmts:
    let optS = optimizePass(s, constFuncs)
    if optS == nil: continue
    if optS.kind == nkBlock and optS.blockStmts.len == 0: continue
    result.add(optS)
    # Dead code elimination: unreachable statements after return or break
    if isTerminatingStmt(optS):
      break

proc optimizeSeq(nodes: seq[AstNode], constFuncs: Table[string, AstNode]): seq[AstNode] =
  result = @[]
  for n in nodes:
    let optN = optimizePass(n, constFuncs)
    if optN != nil:
      result.add(optN)

proc optimizePass(node: AstNode, constFuncs: Table[string, AstNode]): AstNode =
  if node == nil: return nil

  case node.kind:
  of nkProgram:
    node.stmts = optimizeBlockStmts(node.stmts, constFuncs)
    return node

  of nkBlock:
    node.blockStmts = optimizeBlockStmts(node.blockStmts, constFuncs)
    return node

  of nkFunction:
    node.fnBody = optimizePass(node.fnBody, constFuncs)
    var reads = initHashSet[string]()
    var assigns = initHashSet[string]()
    collectLocalVarUsage(node.fnBody, reads, assigns)
    pruneDeadLocals(node.fnBody, reads, assigns)
    return node

  of nkVarDecl, nkGlobalDecl, nkAssignment:
    node.varValue = optimizePass(node.varValue, constFuncs)
    return node

  of nkDestructDecl:
    node.destructVal = optimizePass(node.destructVal, constFuncs)
    return node

  of nkReturn:
    if node.returnVal != nil:
      node.returnVal = optimizePass(node.returnVal, constFuncs)
    return node

  of nkIf:
    node.condition = optimizePass(node.condition, constFuncs)
    node.thenBranch = optimizePass(node.thenBranch, constFuncs)
    if node.elseBranch != nil:
      node.elseBranch = optimizePass(node.elseBranch, constFuncs)

    if node.condition != nil and node.condition.kind == nkLiteral:
      if not node.condition.isString:
        if isZero(node.condition):
          if node.elseBranch != nil: return node.elseBranch
          else: return AstNode(kind: nkBlock, blockStmts: @[])
        else:
          return node.thenBranch
      else:
        if node.condition.strVal.len > 0:
          return node.thenBranch
        else:
          if node.elseBranch != nil: return node.elseBranch
          else: return AstNode(kind: nkBlock, blockStmts: @[])
    return node

  of nkWhile:
    node.whileCondition = optimizePass(node.whileCondition, constFuncs)
    node.whileBody = optimizePass(node.whileBody, constFuncs)
    if node.whileCondition != nil and isZero(node.whileCondition):
      return AstNode(kind: nkBlock, blockStmts: @[])
    return node

  of nkLoop:
    node.loopArgs = optimizeSeq(node.loopArgs, constFuncs)
    node.loopBody = optimizePass(node.loopBody, constFuncs)
    return node

  of nkForeachFile:
    node.fileLoopTarget = optimizePass(node.fileLoopTarget, constFuncs)
    node.fileLoopBody = optimizePass(node.fileLoopBody, constFuncs)
    return node

  of nkForeachMap:
    node.mapLoopTarget = optimizePass(node.mapLoopTarget, constFuncs)
    node.mapLoopBody = optimizePass(node.mapLoopBody, constFuncs)
    return node

  of nkMatch:
    node.matchTarget = optimizePass(node.matchTarget, constFuncs)
    var optBranches: seq[AstNode] = @[]
    for b in node.matchBranches:
      b.branchCond = optimizePass(b.branchCond, constFuncs)
      b.branchBody = optimizePass(b.branchBody, constFuncs)
      optBranches.add(b)
    node.matchBranches = optBranches

    # Constant match folding when target & preceding branch conditions are literals
    if node.matchTarget != nil and node.matchTarget.kind == nkLiteral:
      var allPriorLit = true
      for b in node.matchBranches:
        if b.branchCond == nil:
          if allPriorLit and b.branchBody != nil: return b.branchBody
          break
        if b.branchCond.kind == nkLiteral and b.branchCond.isString == node.matchTarget.isString:
          if b.branchCond.strVal == node.matchTarget.strVal:
            if allPriorLit and b.branchBody != nil: return b.branchBody
            break
        else:
          allPriorLit = false
    return node

  of nkCall, nkCommand:
    node.callArgs = optimizeSeq(node.callArgs, constFuncs)
    # Fold calls to trivial constant-returning functions/macros (e.g., true, false, @ok, @err)
    if constFuncs.hasKey(node.callName):
      var allArgsPure = true
      for a in node.callArgs:
        if not isPure(a):
          allArgsPure = false
          break
      if allArgsPure:
        let lit = constFuncs[node.callName]
        return AstNode(kind: nkLiteral, strVal: lit.strVal, isString: lit.isString, line: node.line)
    return node

  of nkCallDynamic:
    if node.callTarget != nil:
      node.callTarget = optimizePass(node.callTarget, constFuncs)
    node.callArgs = optimizeSeq(node.callArgs, constFuncs)
    return node

  of nkBracket:
    node.children = optimizeSeq(node.children, constFuncs)
    return node

  of nkMapLit:
    node.mapKeys = optimizeSeq(node.mapKeys, constFuncs)
    node.mapValues = optimizeSeq(node.mapValues, constFuncs)
    return node

  of nkMapGet:
    node.targetMap = optimizePass(node.targetMap, constFuncs)
    node.targetKey = optimizePass(node.targetKey, constFuncs)
    return node

  of nkDel:
    node.delMap = optimizePass(node.delMap, constFuncs)
    node.delKey = optimizePass(node.delKey, constFuncs)
    return node

  of nkVarRef, nkLiteral, nkFloatLit, nkInput:
    return node

  of nkBinaryOp:
    node.left = optimizePass(node.left, constFuncs)
    node.right = optimizePass(node.right, constFuncs)

    if node.left != nil and node.right != nil and
       node.left.kind in {nkLiteral, nkFloatLit} and node.right.kind in {nkLiteral, nkFloatLit} and
       not node.left.isString and not node.right.isString:
      try:
        let lval = parseFloat(node.left.strVal)
        let rval = parseFloat(node.right.strVal)
        case node.op
        of "+": return makeNumNode(lval + rval, node.line)
        of "-": return makeNumNode(lval - rval, node.line)
        of "*": return makeNumNode(lval * rval, node.line)
        of "/":
          if rval != 0.0: return makeNumNode(lval / rval, node.line)
        of "%":
          if rval.toInt() != 0: return makeNumNode(float(lval.toInt() mod rval.toInt()), node.line)
        of ">>": return makeNumNode(float(lval.toInt() shr rval.toInt()), node.line)
        of "shl": return makeNumNode(float(lval.toInt() shl rval.toInt()), node.line)
        of "^": return makeNumNode(float(lval.toInt() xor rval.toInt()), node.line)
        of "<": return makeIntNode(if lval < rval: 1 else: 0, node.line)
        of ">": return makeIntNode(if lval > rval: 1 else: 0, node.line)
        of "<=": return makeIntNode(if lval <= rval: 1 else: 0, node.line)
        of ">=": return makeIntNode(if lval >= rval: 1 else: 0, node.line)
        of "==": return makeIntNode(if lval == rval: 1 else: 0, node.line)
        of "!=": return makeIntNode(if lval != rval: 1 else: 0, node.line)
        of "and": return makeIntNode(if (lval != 0.0 and rval != 0.0): 1 else: 0, node.line)
        of "or": return makeIntNode(if (lval != 0.0 or rval != 0.0): 1 else: 0, node.line)
        of "not": return makeIntNode(if rval == 0.0: 1 else: 0, node.line)
        else: discard
      except: discard

    if node.left != nil and node.right != nil and
       node.left.kind == nkLiteral and node.right.kind == nkLiteral and
       node.left.isString and node.right.isString:
      case node.op
      of "==": return makeIntNode(if node.left.strVal == node.right.strVal: 1 else: 0, node.line)
      of "!=": return makeIntNode(if node.left.strVal != node.right.strVal: 1 else: 0, node.line)
      else: discard

    case node.op
    of "+":
      if isZero(node.left): return node.right
      if isZero(node.right): return node.left
    of "-":
      if isZero(node.right): return node.left
    of "*":
      if isOne(node.left): return node.right
      if isOne(node.right): return node.left
      if isZero(node.left) and isPure(node.right): return makeIntNode(0, node.line)
      if isZero(node.right) and isPure(node.left): return makeIntNode(0, node.line)
    of "/":
      if isOne(node.right): return node.left
    of "and":
      if isZero(node.left) and isPure(node.right): return makeIntNode(0, node.line)
      if isZero(node.right) and isPure(node.left): return makeIntNode(0, node.line)
      if isOne(node.left): return node.right
      if isOne(node.right): return node.left
    of "or":
      if isOne(node.left) and isPure(node.right): return makeIntNode(1, node.line)
      if isOne(node.right) and isPure(node.left): return makeIntNode(1, node.line)
      if isZero(node.left): return node.right
      if isZero(node.right): return node.left
    else: discard

    return node

  of nkInfix:
    node.left = optimizePass(node.left, constFuncs)
    node.right = optimizePass(node.right, constFuncs)

    if node.op == "<<":
      if node.left != nil and node.right != nil and
         node.left.kind == nkLiteral and node.left.isString and
         node.right.kind == nkLiteral and node.right.isString:
        return AstNode(kind: nkLiteral, strVal: node.left.strVal & node.right.strVal, isString: true, line: node.line)

      if node.left != nil and node.right != nil and
         node.left.kind == nkLiteral and node.left.isString and
         node.right.kind == nkLiteral and not node.right.isString:
        return AstNode(kind: nkLiteral, strVal: node.left.strVal & node.right.strVal, isString: true, line: node.line)

      if node.left != nil and node.right != nil and
         node.left.kind == nkLiteral and not node.left.isString and
         node.right.kind == nkLiteral and node.right.isString:
        return AstNode(kind: nkLiteral, strVal: node.left.strVal & node.right.strVal, isString: true, line: node.line)

      # Identity: only strip "" when the other side is already guaranteed to be a string!
      if isEmptyString(node.left) and isKnownString(node.right): return node.right
      if isEmptyString(node.right) and isKnownString(node.left): return node.left

    return node

  else:
    return node

# ==============================================================================
# Pass 2: Whole-Program Reachability DCE (Function & Global Tree-Shaking)
# ==============================================================================

proc collectRefs(node: AstNode, funcRefs: var HashSet[string], varRefs: var HashSet[string], allFuncs: Table[string, seq[AstNode]]) =
  if node == nil: return
  case node.kind
  of nkProgram:
    for s in node.stmts: collectRefs(s, funcRefs, varRefs, allFuncs)
  of nkBlock:
    for s in node.blockStmts: collectRefs(s, funcRefs, varRefs, allFuncs)
  of nkFunction:
    collectRefs(node.fnBody, funcRefs, varRefs, allFuncs)
  of nkVarDecl, nkGlobalDecl:
    collectRefs(node.varValue, funcRefs, varRefs, allFuncs)
  of nkAssignment:
    varRefs.incl(node.varName)
    collectRefs(node.varValue, funcRefs, varRefs, allFuncs)
  of nkDestructDecl:
    collectRefs(node.destructVal, funcRefs, varRefs, allFuncs)
  of nkVarRef:
    varRefs.incl(node.refName)
    if allFuncs.hasKey(node.refName):
      funcRefs.incl(node.refName)
  of nkReturn:
    collectRefs(node.returnVal, funcRefs, varRefs, allFuncs)
  of nkIf:
    collectRefs(node.condition, funcRefs, varRefs, allFuncs)
    collectRefs(node.thenBranch, funcRefs, varRefs, allFuncs)
    collectRefs(node.elseBranch, funcRefs, varRefs, allFuncs)
  of nkWhile:
    collectRefs(node.whileCondition, funcRefs, varRefs, allFuncs)
    collectRefs(node.whileBody, funcRefs, varRefs, allFuncs)
  of nkLoop:
    for a in node.loopArgs: collectRefs(a, funcRefs, varRefs, allFuncs)
    collectRefs(node.loopBody, funcRefs, varRefs, allFuncs)
  of nkForeachFile:
    collectRefs(node.fileLoopTarget, funcRefs, varRefs, allFuncs)
    collectRefs(node.fileLoopBody, funcRefs, varRefs, allFuncs)
  of nkForeachMap:
    collectRefs(node.mapLoopTarget, funcRefs, varRefs, allFuncs)
    collectRefs(node.mapLoopBody, funcRefs, varRefs, allFuncs)
  of nkMatch:
    collectRefs(node.matchTarget, funcRefs, varRefs, allFuncs)
    for b in node.matchBranches:
      collectRefs(b.branchCond, funcRefs, varRefs, allFuncs)
      collectRefs(b.branchBody, funcRefs, varRefs, allFuncs)
  of nkMatchBranch:
    collectRefs(node.branchCond, funcRefs, varRefs, allFuncs)
    collectRefs(node.branchBody, funcRefs, varRefs, allFuncs)
  of nkCall, nkCommand:
    if allFuncs.hasKey(node.callName):
      funcRefs.incl(node.callName)
    for a in node.callArgs: collectRefs(a, funcRefs, varRefs, allFuncs)
  of nkCallDynamic:
    collectRefs(node.callTarget, funcRefs, varRefs, allFuncs)
    for a in node.callArgs: collectRefs(a, funcRefs, varRefs, allFuncs)
  of nkBinaryOp, nkInfix:
    collectRefs(node.left, funcRefs, varRefs, allFuncs)
    collectRefs(node.right, funcRefs, varRefs, allFuncs)
  of nkBracket:
    for c in node.children: collectRefs(c, funcRefs, varRefs, allFuncs)
  of nkMapLit:
    for k in node.mapKeys: collectRefs(k, funcRefs, varRefs, allFuncs)
    for v in node.mapValues: collectRefs(v, funcRefs, varRefs, allFuncs)
  of nkMapGet:
    collectRefs(node.targetMap, funcRefs, varRefs, allFuncs)
    collectRefs(node.targetKey, funcRefs, varRefs, allFuncs)
  of nkDel:
    collectRefs(node.delMap, funcRefs, varRefs, allFuncs)
    collectRefs(node.delKey, funcRefs, varRefs, allFuncs)
  else: discard

proc shakeProgram(prog: AstNode) =
  if prog == nil or prog.kind != nkProgram: return

  var allFuncs = initTable[string, seq[AstNode]]()
  var pureGlobals = initTable[string, seq[AstNode]]()

  for s in prog.stmts:
    if s == nil: continue
    if s.kind == nkFunction:
      if not allFuncs.hasKey(s.fnName): allFuncs[s.fnName] = @[]
      allFuncs[s.fnName].add(s)
    elif s.kind == nkGlobalDecl and isPure(s.varValue):
      if not pureGlobals.hasKey(s.varName): pureGlobals[s.varName] = @[]
      pureGlobals[s.varName].add(s)

  var liveFuncs = initHashSet[string]()
  var liveGlobals = initHashSet[string]()
  var funcQueue: seq[string] = @[]
  var globalQueue: seq[string] = @[]

  proc markFunc(name: string) =
    if allFuncs.hasKey(name) and name notin liveFuncs:
      liveFuncs.incl(name)
      funcQueue.add(name)

  proc markGlobal(name: string) =
    if pureGlobals.hasKey(name) and name notin liveGlobals:
      liveGlobals.incl(name)
      globalQueue.add(name)

  # Seed roots: main, all exposed functions, and all non-function / impure top-level statements
  markFunc("main")
  for s in prog.stmts:
    if s == nil: continue
    if s.kind == nkFunction:
      if s.fnExpo:
        markFunc(s.fnName)
    elif s.kind == nkGlobalDecl and isPure(s.varValue):
      discard # Only kept if referenced by live code
    else:
      var fRefs = initHashSet[string]()
      var vRefs = initHashSet[string]()
      collectRefs(s, fRefs, vRefs, allFuncs)
      for f in fRefs: markFunc(f)
      for v in vRefs: markGlobal(v)

  # BFS worklist to fixed point
  var fIdx = 0
  var gIdx = 0
  while fIdx < funcQueue.len or gIdx < globalQueue.len:
    while fIdx < funcQueue.len:
      let fnName = funcQueue[fIdx]
      inc fIdx
      for fnNode in allFuncs[fnName]:
        var fRefs = initHashSet[string]()
        var vRefs = initHashSet[string]()
        collectRefs(fnNode.fnBody, fRefs, vRefs, allFuncs)
        for f in fRefs: markFunc(f)
        for v in vRefs: markGlobal(v)
    while gIdx < globalQueue.len:
      let gName = globalQueue[gIdx]
      inc gIdx
      for gNode in pureGlobals[gName]:
        var fRefs = initHashSet[string]()
        var vRefs = initHashSet[string]()
        collectRefs(gNode.varValue, fRefs, vRefs, allFuncs)
        for f in fRefs: markFunc(f)
        for v in vRefs: markGlobal(v)

  var kept: seq[AstNode] = @[]
  for s in prog.stmts:
    if s == nil: continue
    if s.kind == nkFunction:
      if s.fnName in liveFuncs:
        kept.add(s)
    elif s.kind == nkGlobalDecl and isPure(s.varValue):
      if s.varName in liveGlobals:
        kept.add(s)
    else:
      kept.add(s)
  prog.stmts = kept

# ==============================================================================
# Pass 3: Static Auto-Unwrap Elision (Interprocedural Fixed-Point Analysis)
# ==============================================================================

const NonResultBuiltins = [
  "sizeof", "typeof", "int", "string", "float", "substring",
  "__string_ord", "__string_char", "__math_xor", "__file_size",
  "__sys_getenv", "__sys_time_now", "__proc_sleep_ms", "__net_sendfile",
  "__sys_collection_delete", "sys_argc", "sys_argv", "sys_open",
  "sys_read", "sys_write", "sys_close", "sys_mkdir", "sys_access",
  "sys_exec", "sys_err", "read_file", "proc_pid", "proc_fork",
  "proc_wait", "proc_wait_nohang", "__proc_wait_status", "proc_exit", "proc_sleep",
  "net_create", "net_bind", "net_listen", "net_accept", "net_connect",
  "net_send", "net_recv", "net_close", "set_index", "prints", "break",
  "extern", "input"
].toHashSet()

proc elideAutoUnwrap(prog: AstNode) =
  if prog == nil or prog.kind != nkProgram: return

  var funcDefs = initTable[string, AstNode]()
  var funcDup = initHashSet[string]()
  var canReturnResult = initTable[string, bool]()
  var paramCanBeResult = initTable[string, seq[bool]]()
  var localCanBeResult = initTable[string, Table[string, bool]]()
  var globalCanBeResult = initTable[string, bool]()
  var addrTaken = initHashSet[string]()

  for s in prog.stmts:
    if s != nil and s.kind == nkFunction:
      if funcDefs.hasKey(s.fnName): funcDup.incl(s.fnName)
      funcDefs[s.fnName] = s
      canReturnResult[s.fnName] = false
      var pFlags = newSeq[bool](s.fnArgs.len)
      for i in 0 ..< pFlags.len: pFlags[i] = s.fnExpo
      paramCanBeResult[s.fnName] = pFlags
      localCanBeResult[s.fnName] = initTable[string, bool]()
    elif s != nil and s.kind == nkGlobalDecl:
      globalCanBeResult[s.varName] = false

  # Collect functions whose address is taken via $fnName
  proc scanAddrTaken(n: AstNode) =
    if n == nil: return
    case n.kind
    of nkProgram:
      for s in n.stmts: scanAddrTaken(s)
    of nkBlock:
      for s in n.blockStmts: scanAddrTaken(s)
    of nkFunction: scanAddrTaken(n.fnBody)
    of nkVarDecl, nkGlobalDecl, nkAssignment: scanAddrTaken(n.varValue)
    of nkDestructDecl: scanAddrTaken(n.destructVal)
    of nkVarRef:
      if funcDefs.hasKey(n.refName): addrTaken.incl(n.refName)
    of nkReturn: scanAddrTaken(n.returnVal)
    of nkIf:
      scanAddrTaken(n.condition); scanAddrTaken(n.thenBranch); scanAddrTaken(n.elseBranch)
    of nkWhile:
      scanAddrTaken(n.whileCondition); scanAddrTaken(n.whileBody)
    of nkLoop:
      for a in n.loopArgs: scanAddrTaken(a)
      scanAddrTaken(n.loopBody)
    of nkForeachFile:
      scanAddrTaken(n.fileLoopTarget); scanAddrTaken(n.fileLoopBody)
    of nkForeachMap:
      scanAddrTaken(n.mapLoopTarget); scanAddrTaken(n.mapLoopBody)
    of nkMatch:
      scanAddrTaken(n.matchTarget)
      for b in n.matchBranches:
        scanAddrTaken(b.branchCond); scanAddrTaken(b.branchBody)
    of nkCall, nkCommand, nkCallDynamic:
      scanAddrTaken(n.callTarget)
      for a in n.callArgs: scanAddrTaken(a)
    of nkBinaryOp, nkInfix:
      scanAddrTaken(n.left); scanAddrTaken(n.right)
    of nkBracket:
      for c in n.children: scanAddrTaken(c)
    of nkMapLit:
      for k in n.mapKeys: scanAddrTaken(k)
      for v in n.mapValues: scanAddrTaken(v)
    of nkMapGet:
      scanAddrTaken(n.targetMap); scanAddrTaken(n.targetKey)
    of nkDel:
      scanAddrTaken(n.delMap); scanAddrTaken(n.delKey)
    else: discard

  scanAddrTaken(prog)
  for fnName in addrTaken:
    if paramCanBeResult.hasKey(fnName):
      for i in 0 ..< paramCanBeResult[fnName].len:
        paramCanBeResult[fnName][i] = true
  for fnName in funcDup:
    canReturnResult[fnName] = true

  proc exprCanBeResult(n: AstNode, curFn: string): bool =
    if n == nil: return false
    case n.kind
    of nkLiteral, nkFloatLit, nkBinaryOp, nkInfix, nkMapLit, nkInput:
      return false
    of nkBracket:
      if n.children.len == 0: return false
      let first = n.children[0]
      if first == nil: return false
      if first.kind in {nkFloatLit, nkMapLit, nkBracket}: return false
      if first.kind == nkLiteral:
        if not first.isString: return false
        return first.strVal in ["ok", "error"]
      return true
    of nkVarRef:
      if curFn.len > 0 and funcDefs.hasKey(curFn):
        let fnNode = funcDefs[curFn]
        for idx, pname in fnNode.fnArgs:
          if pname == n.refName:
            if idx < paramCanBeResult[curFn].len and paramCanBeResult[curFn][idx]:
              return true
            if localCanBeResult[curFn].getOrDefault(n.refName, false):
              return true
            return false
        if localCanBeResult[curFn].hasKey(n.refName):
          return localCanBeResult[curFn][n.refName]
      if globalCanBeResult.hasKey(n.refName):
        return globalCanBeResult[n.refName]
      return true
    of nkCall, nkCommand:
      if n.callName in NonResultBuiltins: return false
      if funcDefs.hasKey(n.callName):
        return canReturnResult[n.callName]
      return true
    of nkCallDynamic, nkMapGet:
      return true
    else:
      return true

  proc analyzeStmt(n: AstNode, curFn: string, changed: var bool) =
    if n == nil: return
    case n.kind
    of nkProgram:
      for s in n.stmts:
        if s != nil and s.kind == nkFunction:
          analyzeStmt(s.fnBody, s.fnName, changed)
        else:
          analyzeStmt(s, "", changed)
    of nkBlock:
      for s in n.blockStmts: analyzeStmt(s, curFn, changed)
    of nkVarDecl:
      analyzeStmt(n.varValue, curFn, changed)
      if curFn.len > 0:
        if not localCanBeResult[curFn].hasKey(n.varName):
          localCanBeResult[curFn][n.varName] = false
        if exprCanBeResult(n.varValue, curFn) and not localCanBeResult[curFn][n.varName]:
          localCanBeResult[curFn][n.varName] = true
          changed = true
      else:
        if not globalCanBeResult.hasKey(n.varName):
          globalCanBeResult[n.varName] = false
        if exprCanBeResult(n.varValue, curFn) and not globalCanBeResult[n.varName]:
          globalCanBeResult[n.varName] = true
          changed = true
    of nkGlobalDecl:
      analyzeStmt(n.varValue, curFn, changed)
      if not globalCanBeResult.hasKey(n.varName):
        globalCanBeResult[n.varName] = false
      if exprCanBeResult(n.varValue, curFn) and not globalCanBeResult[n.varName]:
        globalCanBeResult[n.varName] = true
        changed = true
    of nkAssignment:
      analyzeStmt(n.varValue, curFn, changed)
      if exprCanBeResult(n.varValue, curFn):
        if curFn.len > 0 and localCanBeResult[curFn].hasKey(n.varName):
          if not localCanBeResult[curFn][n.varName]:
            localCanBeResult[curFn][n.varName] = true
            changed = true
        elif curFn.len > 0 and funcDefs.hasKey(curFn):
          var isParam = false
          for idx, pname in funcDefs[curFn].fnArgs:
            if pname == n.varName:
              isParam = true
              if not paramCanBeResult[curFn][idx]:
                paramCanBeResult[curFn][idx] = true
                changed = true
          if not isParam:
            if not globalCanBeResult.getOrDefault(n.varName, false):
              globalCanBeResult[n.varName] = true
              changed = true
        else:
          if not globalCanBeResult.getOrDefault(n.varName, false):
            globalCanBeResult[n.varName] = true
            changed = true
    of nkDestructDecl:
      analyzeStmt(n.destructVal, curFn, changed)
      if curFn.len > 0:
        for nm in n.destructNames:
          if not localCanBeResult[curFn].getOrDefault(nm, false):
            localCanBeResult[curFn][nm] = true
            changed = true
    of nkReturn:
      analyzeStmt(n.returnVal, curFn, changed)
      if curFn.len > 0 and not canReturnResult[curFn]:
        if exprCanBeResult(n.returnVal, curFn):
          canReturnResult[curFn] = true
          changed = true
    of nkIf:
      analyzeStmt(n.condition, curFn, changed)
      analyzeStmt(n.thenBranch, curFn, changed)
      analyzeStmt(n.elseBranch, curFn, changed)
    of nkWhile:
      analyzeStmt(n.whileCondition, curFn, changed)
      analyzeStmt(n.whileBody, curFn, changed)
    of nkLoop:
      if curFn.len > 0 and n.loopArgs.len > 0 and n.loopArgs[0] != nil:
        let iterNm = if n.loopArgs[0].kind == nkVarRef: n.loopArgs[0].refName elif n.loopArgs[0].kind == nkLiteral: n.loopArgs[0].strVal else: ""
        if iterNm.len > 0 and not localCanBeResult[curFn].hasKey(iterNm):
          localCanBeResult[curFn][iterNm] = false
      for a in n.loopArgs: analyzeStmt(a, curFn, changed)
      analyzeStmt(n.loopBody, curFn, changed)
    of nkForeachFile:
      if curFn.len > 0 and not localCanBeResult[curFn].hasKey(n.fileLoopVar):
        localCanBeResult[curFn][n.fileLoopVar] = false
      analyzeStmt(n.fileLoopTarget, curFn, changed)
      analyzeStmt(n.fileLoopBody, curFn, changed)
    of nkForeachMap:
      if curFn.len > 0:
        if n.mapLoopKey.len > 0 and not localCanBeResult[curFn].hasKey(n.mapLoopKey):
          localCanBeResult[curFn][n.mapLoopKey] = false
        if n.mapLoopVal.len > 0 and not localCanBeResult[curFn].getOrDefault(n.mapLoopVal, false):
          localCanBeResult[curFn][n.mapLoopVal] = true
          changed = true
      analyzeStmt(n.mapLoopTarget, curFn, changed)
      analyzeStmt(n.mapLoopBody, curFn, changed)
    of nkMatch:
      analyzeStmt(n.matchTarget, curFn, changed)
      for b in n.matchBranches:
        analyzeStmt(b.branchCond, curFn, changed)
        analyzeStmt(b.branchBody, curFn, changed)
    of nkCall, nkCommand:
      for a in n.callArgs: analyzeStmt(a, curFn, changed)
      if funcDefs.hasKey(n.callName):
        for i, a in n.callArgs:
          if i < paramCanBeResult[n.callName].len and not paramCanBeResult[n.callName][i]:
            if exprCanBeResult(a, curFn):
              paramCanBeResult[n.callName][i] = true
              changed = true
    of nkCallDynamic:
      analyzeStmt(n.callTarget, curFn, changed)
      for a in n.callArgs: analyzeStmt(a, curFn, changed)
    of nkBinaryOp, nkInfix:
      analyzeStmt(n.left, curFn, changed)
      analyzeStmt(n.right, curFn, changed)
    of nkBracket:
      for c in n.children: analyzeStmt(c, curFn, changed)
    of nkMapLit:
      for k in n.mapKeys: analyzeStmt(k, curFn, changed)
      for v in n.mapValues: analyzeStmt(v, curFn, changed)
    of nkMapGet:
      analyzeStmt(n.targetMap, curFn, changed)
      analyzeStmt(n.targetKey, curFn, changed)
    of nkDel:
      analyzeStmt(n.delMap, curFn, changed)
      analyzeStmt(n.delKey, curFn, changed)
    else: discard

  for iter in 0 ..< 16:
    var changed = false
    analyzeStmt(prog, "", changed)
    if not changed: break

  # Annotate call sites to provably non-Result functions with autoUnwrap = true (skip unwrap!)
  proc applyElision(n: AstNode) =
    if n == nil: return
    case n.kind
    of nkProgram:
      for s in n.stmts: applyElision(s)
    of nkBlock:
      for s in n.blockStmts: applyElision(s)
    of nkFunction: applyElision(n.fnBody)
    of nkVarDecl, nkGlobalDecl, nkAssignment: applyElision(n.varValue)
    of nkDestructDecl: applyElision(n.destructVal)
    of nkReturn: applyElision(n.returnVal)
    of nkIf:
      applyElision(n.condition); applyElision(n.thenBranch); applyElision(n.elseBranch)
    of nkWhile:
      applyElision(n.whileCondition); applyElision(n.whileBody)
    of nkLoop:
      for a in n.loopArgs: applyElision(a)
      applyElision(n.loopBody)
    of nkForeachFile:
      applyElision(n.fileLoopTarget); applyElision(n.fileLoopBody)
    of nkForeachMap:
      applyElision(n.mapLoopTarget); applyElision(n.mapLoopBody)
    of nkMatch:
      applyElision(n.matchTarget)
      for b in n.matchBranches:
        applyElision(b.branchCond); applyElision(b.branchBody)
    of nkCall, nkCommand:
      for a in n.callArgs: applyElision(a)
      if funcDefs.hasKey(n.callName) and not canReturnResult[n.callName]:
        n.autoUnwrap = true
    of nkCallDynamic:
      applyElision(n.callTarget)
      for a in n.callArgs: applyElision(a)
    of nkBinaryOp, nkInfix:
      applyElision(n.left); applyElision(n.right)
    of nkBracket:
      for c in n.children: applyElision(c)
    of nkMapLit:
      for k in n.mapKeys: applyElision(k)
      for v in n.mapValues: applyElision(v)
    of nkMapGet:
      applyElision(n.targetMap); applyElision(n.targetKey)
    of nkDel:
      applyElision(n.delMap); applyElision(n.delKey)
    else: discard

  applyElision(prog)

proc optimize*(node: AstNode): AstNode =
  if node == nil: return nil
  var current = node
  # 1. Constant function folding + constant folding + intra-function DCE
  let constFuncs = collectConstFuncs(current)
  for pass in 0 ..< 2:
    current = optimizePass(current, constFuncs)
  # 2. Whole-program function & global tree-shaking
  shakeProgram(current)
  # 3. Static interprocedural auto-unwrap elision
  elideAutoUnwrap(current)
  return current
