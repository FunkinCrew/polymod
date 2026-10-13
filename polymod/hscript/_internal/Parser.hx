/*
 * Copyright (C)2008-2017 Haxe Foundation
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 */

package polymod.hscript._internal;

import polymod.hscript._internal.Expr;
import polymod.util.DefineUtil;

using Lambda;

enum Token
{
  TEof;
  TConst(c:Const);
  TId(s:String);
  TOp(s:String);
  TPOpen;
  TPClose;
  TBrOpen;
  TBrClose;
  TDot;
  TQuestionDot;
  TComma;
  TSemicolon;
  TBkOpen;
  TBkClose;
  TQuestion;
  TDoubleDot;
  TMeta(s:String);
  TPrepro(s:String);
  TRegex(r:String, opt:String);
}

// NOTE: Refers to string interpolation

private enum InterpState
{
  Literal;
  Interp;
  Ident;
  Expr(depth:Int, ?quoteChar:Int);
}

#if hscript_typer
@:access(polymod.hscript._internal.PolymodTyperEx)
#end
class Parser
{
  // config / variables
  public var line:Int;
  public var opChars:String;
  public var identChars:String;
  public var opPriority:Map<String, Int>;
  public var opRightAssoc:Map<String, Bool>;

  /**
    allows checking for #if / #else in code
  **/
  public static var preprocessorValues(get, default):Map<String, Dynamic>;

  // Set of Haxe keywords that cannot be used as names
  public static final keywords:Array<String> = [
    "abstract",
    "break",
    "case",
    "cast",
    "catch",
    "class",
    "continue",
    "default",
    "do",
    "else",
    "enum",
    "extends",
    "extern",
    "false",
    "final",
    "for",
    "function",
    "if",
    "implements",
    "import",
    "in",
    "inline",
    "interface",
    "macro",
    "new",
    "null",
    "override",
    "package",
    "private",
    "public",
    "return",
    "static",
    "switch",
    "this",
    "throw",
    "true",
    "try",
    "typedef",
    "untyped",
    "using",
    "var",
    "while",
    "dynamic",
    "overload"
  ];

  /**
    activate JSON compatibility
  **/
  public var allowJSON:Bool;

  /**
    allow types declarations
  **/
  public var allowTypes:Bool;

  /**
    allow haxe metadata declarations
  **/
  public var allowMetadata:Bool;

  /**
    resume from parsing errors (when parsing incomplete code, during completion for example)
  **/
  public var resumeErrors:Bool;

  // implementation
  var input:String;
  var readPos:Int;
  var offset:Int;
  var currentPos(get, never):Int;
  var char:Int;
  var ops:Array<Bool>;
  var idents:Array<Bool>;
  var uid:Int = 0;
  var packageSet:Bool = false;
  #if hscriptPos
  var origin:String;
  var tokenMin:Int;
  var tokenMax:Int;
  var oldTokenMin:Int;
  var oldTokenMax:Int;
  var tokens:List<
    {min:Int, max:Int, t:Token}>;
  #else
  static inline var p1 = 0;
  static inline var tokenMin = 0;
  static inline var tokenMax = 0;

  var tokens:haxe.ds.GenericStack<Token>;
  #end

  public function new()
  {
    line = 1;
    opChars = "+*/-=!><&|^%~?";
    identChars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_";
    var priorities = [
      ["%"],
      ["*", "/"],
      ["+", "-"],
      ["<<", ">>", ">>>"],
      ["|", "&", "^"],
      ["is"],
      [
        "==",
        "!=",
        ">",
        "<",
        ">=",
        "<="
      ],
      ["..."],
      ["&&"],
      ["||"],
      ["??"],
      [
        "=",
        "+=",
        "-=",
        "*=",
        "/=",
        "%=",
        "<<=",
        ">>=",
        ">>>=",
        "??" + "=",
        "|=",
        "&=",
        "^=",
        "=>"
      ],
      ["->"],
      ["in"]
    ];
    opPriority = new Map();
    opRightAssoc = new Map();
    for (i in 0...priorities.length) for (x in priorities[i])
    {
      opPriority.set(x, i);
      if (i == 11) opRightAssoc.set(x, true);
    }
    for (x in ["!", "++", "--", "~"]) // unary "-" handled in parser directly!
      opPriority.set(x, x == "++" || x == "--" ? -1 : -2);
  }

  inline function get_currentPos() return readPos + offset;

  public inline function error(err, pmin, pmax)
  {
    if (!resumeErrors) #if hscriptPos
      throw new Error(err, pmin, pmax, origin, line);
    #else
      throw err;
    #end
  }

  public function invalidChar(c)
  {
    error(EInvalidChar(c), readPos - 1, readPos - 1);
  }

  function initParser(origin, pos)
  {
    // line=1 - don't reset line : it might be set manually
    preprocStack = [];
    preprocessing = false;
    #if hscriptPos
    this.origin = origin;
    readPos = 0;
    tokenMin = oldTokenMin = pos;
    tokenMax = oldTokenMax = pos;
    tokens = new List();
    #else
    tokens = new haxe.ds.GenericStack<Token>();
    #end
    offset = pos;
    char = -1;
    ops = new Array();
    idents = new Array();
    uid = 0;
    for (i in 0...opChars.length) ops[opChars.charCodeAt(i)] = true;
    for (i in 0...identChars.length) idents[identChars.charCodeAt(i)] = true;
  }

  public function parseString(s:String, ?origin:String = "hscript", ?position:Int = 0)
  {
    initParser(origin, position);
    input = s;
    readPos = 0;
    var a = new Array();
    while (true)
    {
      var tk = token();
      if (tk == TEof) break;
      push(tk);
      parseFullExpr(a);
    }
    return if (a.length == 1) a[0] else mk(EBlock(a), 0);
  }

  function unexpected(tk):Null<Dynamic>
  {
    error(EUnexpected(tokenString(tk)), tokenMin, tokenMax);
    return null;
  }

  inline function push(tk)
  {
    #if hscriptPos
    tokens.push({
      t: tk,
      min: tokenMin,
      max: tokenMax
    });
    tokenMin = oldTokenMin;
    tokenMax = oldTokenMax;
    #else
    tokens.add(tk);
    #end
  }

  inline function ensure(tk)
  {
    var t = token();
    if (t != tk) unexpected(t);
  }

  inline function ensureToken(tk)
  {
    var t = token();
    if (!Type.enumEq(t, tk)) unexpected(t);
  }

  function maybe(tk)
  {
    var t = token();
    if (Type.enumEq(t, tk)) return true;
    push(t);
    return false;
  }

  function getIdent()
  {
    var tk = token();
    switch (tk)
    {
      case TId(id):
        return id;
      default:
        unexpected(tk);
        return null;
    }
  }

  inline function expr(e:Expr)
  {
    #if hscriptPos
    return e.e;
    #else
    return e;
    #end
  }

  inline function pmin(e:Expr)
  {
    #if hscriptPos
    return e == null ? 0 : e.pmin;
    #else
    return 0;
    #end
  }

  inline function pmax(e:Expr)
  {
    #if hscriptPos
    return e == null ? 0 : e.pmax;
    #else
    return 0;
    #end
  }

  inline function mk(e, ?pmin, ?pmax):Null<Expr>
  {
    #if hscriptPos
    if (e == null) return null;
    if (pmin == null) pmin = tokenMin;
    if (pmax == null) pmax = tokenMax;
    return {
      e: e,
      pmin: pmin,
      pmax: pmax,
      origin: origin,
      line: line
    };
    #else
    return e;
    #end
  }

  function isBlock(e)
  {
    if (e == null) return false;
    return switch (expr(e))
    {
      case EBlock(_), EObject(_), ESwitch(_):
        true;
      case EFunction(_, e, _, _):
        isBlock(e);
      case EVar(_, t, e) | EFinal(_, t, e):
        e != null ? isBlock(e) : t != null ? t.match(CTAnon(_)) : false;
      case EIf(_, e1, e2):
        if (e2 != null) isBlock(e2) else isBlock(e1);
      case EBinop(_, _, e):
        isBlock(e);
      case EUnop(_, prefix, e): !prefix && isBlock(e);
      case EWhile(_, e):
        isBlock(e);
      case EDoWhile(_, e):
        isBlock(e);
      case EFor(_, _, e), EForGen(_, e):
        isBlock(e);
      case EReturn(e): e != null && isBlock(e);
      case ETry(_, c):
        isBlock(c[0].e);
      case EMeta(_, _, e):
        isBlock(e);
      default:
        false;
    }
  }

  function parseFullExpr(exprs:Array<Expr>)
  {
    var e = parseExpr();
    exprs.push(e);

    var tk = token();

    var isFinal = false;
    var isStatic = false;

    switch (expr(e))
    {
      case EVar(_, _, _, staticVal):
        isStatic = staticVal;
      case EFinal(_, _, _, staticVal):
        isFinal = true;
        isStatic = staticVal;
      default:
    }

    var isVarDecl = switch (expr(e))
    {
      case EVar(_) | EFinal(_):
        true;
      default:
        false;
    };

    while (tk == TComma && e != null && isVarDecl)
    {
      e = parseStructure(isFinal ? "final" : "var");
      if (isStatic)
      {
        e = switch (expr(e))
        {
          case EVar(n, t, ex):
            mk(EVar(n, t, ex, true), pmin(e), pmax(e));
          case EFinal(n, t, ex):
            mk(EFinal(n, t, ex, true), pmin(e), pmax(e));
          default:
            e;
        }
      }

      isVarDecl = switch (expr(e))
      {
        case EVar(_) | EFinal(_):
          true;
        default:
          false;
      };

      exprs.push(e);
      tk = token();
    }

    if (tk != TSemicolon && tk != TEof)
    {
      if (isBlock(e)) push(tk);
      else
        unexpected(tk);
    }
  }

  function parseObject(p1)
  {
    // parse object
    var fl = new Array();
    while (true)
    {
      var tk = token();
      var id = null;
      switch (tk)
      {
        case TId(i):
          id = i;
        case TConst(c):
          if (!allowJSON) unexpected(tk);
          switch (c)
          {
            case CString(s):
              id = s;
            default:
              unexpected(tk);
          }
        case TBrClose:
          break;
        default:
          unexpected(tk);
          break;
      }
      ensure(TDoubleDot);
      fl.push({
        name: id,
        e: parseExpr()
      });
      tk = token();
      switch (tk)
      {
        case TBrClose:
          break;
        case TComma:
        default:
          unexpected(tk);
      }
    }
    return parseExprNext(mk(EObject(fl), p1));
  }

  /**
   * Transform an Expr to an Argument for lambda functions
   *
   * @param e The expression
   * @return The function argument
   */
  function exprToArg(e:Expr):Argument
  {
    return switch (expr(e))
    {
      case EIdent(v):
        {
          name: v,
          t: null,
          opt: false,
          value: null
        };
      case ECheckType(expr(_) => EIdent(v), t):
        {
          name: v,
          t: t,
          opt: false,
          value: null
        };
      case EBinop("=", expr(_) => EIdent(v), def):
        {
          name: v,
          t: null,
          opt: false,
          value: def
        };
      case EBinop("=", expr(_) => ECheckType(expr(_) => EIdent(v), t), def):
        {
          name: v,
          t: t,
          opt: false,
          value: def
        };
      default:
        null;
    }
  }

  function parseExpr():Expr
  {
    var tk = token();
    #if hscriptPos
    var p1 = tokenMin;
    #end
    switch (tk)
    {
      case TId(id):
        var e = parseStructure(id);
        if (e == null) e = mk(EIdent(id));
        return parseExprNext(e);
      case TConst(c):
        switch (c)
        {
          case CString(s, true):
            return parseExprNext(interpolate(s));
          default:
            return parseExprNext(mk(EConst(c)));
        }
      case TPOpen:
        tk = token();
        if (tk == TPClose)
        {
          ensureToken(TOp("->"));
          return mk(EFunction([], mk(EReturn(parseExpr()), p1)), p1);
        }

        var isOpt = false;
        if (tk == TQuestion)
        {
          isOpt = true;
          tk = token();
        }

        push(tk);
        var e = parseExpr();
        tk = token();

        switch (tk)
        {
          case TPClose:
            preprocessing = false;
            if (maybe(TOp("->")))
            {
              var arg = exprToArg(e);
              if (arg == null) return unexpected(tk);
              arg.opt = isOpt;
              return mk(EFunction([arg], mk(EReturn(parseExpr()), p1)), p1);
            }
            return parseExprNext(mk(EParent(e), p1, tokenMax));

          case TDoubleDot:
            var t = parseType();
            var v0 = maybe(TOp("=")) ? parseExpr() : null;

            tk = token();
            switch (tk)
            {
              case TPClose:
                if (maybe(TOp("->")))
                {
                  switch (expr(e))
                  {
                    case EIdent(v):
                      var arg:Argument = {
                        name: v,
                        t: t,
                        value: v0,
                        opt: isOpt
                      };
                      return mk(EFunction([arg], mk(EReturn(parseExpr()), p1)), p1);
                    default:
                  }
                }

                var e2 = mk(ECheckType(e, t), p1, tokenMax);
                if (v0 != null) e2 = mk(EBinop("=", e2, v0), p1, tokenMax);
                return parseExprNext(e2);
              case TComma:
                switch (expr(e))
                {
                  case EIdent(v):
                    return parseLambda([{
                      name: v,
                      t: t,
                      value: v0
                    }], p1);
                  default:
                }
              default:
            }
          case TComma:
            switch (expr(e))
            {
              case EIdent(v):
                return parseLambda([{
                  name: v
                }], p1);
              default:
            }
          default:
        }
        return unexpected(tk);
      case TBrOpen:
        tk = token();
        switch (tk)
        {
          case TBrClose:
            return parseExprNext(mk(EObject([]), p1));
          case TId(_):
            var tk2 = token();
            push(tk2);
            push(tk);
            switch (tk2)
            {
              case TDoubleDot:
                return parseExprNext(parseObject(p1));
              default:
            }
          case TConst(c):
            if (allowJSON)
            {
              switch (c)
              {
                case CString(_):
                  var tk2 = token();
                  push(tk2);
                  push(tk);
                  switch (tk2)
                  {
                    case TDoubleDot:
                      return parseExprNext(parseObject(p1));
                    default:
                  }
                default:
                  push(tk);
              }
            }
            else push(tk);
          default:
            push(tk);
        }
        var a = new Array();
        while (true)
        {
          parseFullExpr(a);
          tk = token();
          if (tk == TBrClose || (resumeErrors && tk == TEof)) break;
          push(tk);
        }
        return mk(EBlock(a), p1);
      case TOp(op):
        if (op == "-")
        {
          var start = tokenMin;
          var e = parseExpr();
          if (e == null) return makeUnop(op, e);
          switch (expr(e))
          {
            case EConst(CInt(i)):
              return mk(EConst(CInt(-i)), start, pmax(e));
            case EConst(CFloat(f)):
              return mk(EConst(CFloat(-f)), start, pmax(e));
            default:
              return makeUnop(op, e);
          }
        }
        if (opPriority.get(op) < 0) return makeUnop(op, parseExpr());
        if (op == "...") return makeUnop(op, parseExpr());
        return unexpected(tk);
      case TBkOpen:
        var a = new Array();
        tk = token();
        var first = true;
        while (tk != TBkClose && (!resumeErrors || tk != TEof))
        {
          if (!first)
          {
            if (tk != TComma) unexpected(tk);
            else
            {
              tk = token();
              if (tk == TBkClose) break;
            }
          }
          first = false;
          push(tk);
          a.push(parseExpr());
          tk = token();
        }
        if (a.length == 1 && a[0] != null) switch (expr(a[0]))
        {
          case EFor(_), EWhile(_), EDoWhile(_), EForGen(_):
            return parseExprNext(mk(EComprehension(a[0], isMapCompr(a[0])), p1));
          default:
        }
        return parseExprNext(mk(EArrayDecl(a), p1));
      case TMeta(id) if (allowMetadata):
        var args = parseMetaArgs();
        return mk(EMeta(id, args, parseExpr()), p1);
      case TRegex(r, opt):
        return parseExprNext(mk(EEReg(r, opt), p1, tokenMax));
      default:
        return unexpected(tk);
    }
  }

  function parseLambda(args:Array<Argument>, pmin)
  {
    while (true)
    {
      var arg:Argument = {
        name: null
      };
      if (maybe(TQuestion)) arg.opt = true;
      arg.name = getIdent();
      checkName(arg.name, "function argument");

      if (allowTypes && maybe(TDoubleDot)) arg.t = parseType();
      if (maybe(TOp("="))) arg.value = parseExpr();

      args.push(arg);

      var tk = token();
      switch (tk)
      {
        case TComma:
        case TPClose:
          break;
        default:
          unexpected(tk);
          break;
      }
    }
    ensureToken(TOp("->"));
    return mk(EFunction(args, mk(EReturn(parseExpr()), pmin)), pmin);
  }

  function parseMetaArgs()
  {
    var tk = token();
    if (tk != TPOpen)
    {
      push(tk);
      return null;
    }
    var args = [];
    tk = token();
    if (tk != TPClose)
    {
      push(tk);
      while (true)
      {
        args.push(parseExpr());
        switch (token())
        {
          case TComma:
          case TPClose:
            break;
          case tk:
            unexpected(tk);
        }
      }
    }
    return args;
  }

  function checkRequireMeta(meta:Metadata, name:String, type:String):Void
  {
    for (m in meta)
    {
      if (m.name == ':require')
      {
        var e = m.params[0];
        var valid:Bool = evalPreproCond(e);
        if (!valid)
        {
          error(ECustom('$type $name requires ${Printer.preprocessErrorToString(e)} to be used.'), currentPos, currentPos);
        }
      }
    }
  }

  function checkName(name:String, type:String, isType:Bool = false):Void
  {
    if (keywords.contains(name) && !(name == "new" && type == "function"))
    {
      error(EUnexpectedKeyword(name, type), currentPos, currentPos);
    }
    else if (isType && !~/^_*[A-Z]/.match(name))
    {
      error(EInvalidTypeName(type), currentPos, currentPos);
    }
  }

  function isMapCompr(e:Expr):Bool
  {
    return switch (expr(e))
    {
      case EFor(_, _, e2):
        isMapCompr(e2);
      case EForGen(_, e2):
        isMapCompr(e2);
      case EWhile(_, e2):
        isMapCompr(e2);
      case EDoWhile(_, e2):
        isMapCompr(e2);
      case EIf(_, e1, e2):
        var m1:Bool = isMapCompr(e1);
        var m2:Bool = e2 == null ? m1 : isMapCompr(e2);
        if (m1 != m2)
        {
          error(ECustom('Invalid mixed comprehension (had both "${Printer.toString(e1)}" and "${Printer.toString(e2)}").'), pmin(e), pmax(e));
          return false;
        }
        return m1;
      case EBlock([e]):
        isMapCompr(e);
      case EParent(e2):
        isMapCompr(e2);
      case EMeta(_, _, e):
        isMapCompr(e);
      case EBinop('=>', _, _):
        true;
      default:
        false;
    }
  }

  function makeUnop(op, e)
  {
    if (e == null && resumeErrors) return null;
    return switch (expr(e))
    {
      case EBinop(bop, e1, e2):
        mk(EBinop(bop, makeUnop(op, e1), e2), pmin(e1), pmax(e2));
      case ETernary(e1, e2, e3):
        mk(ETernary(makeUnop(op, e1), e2, e3), pmin(e1), pmax(e3));
      default:
        mk(EUnop(op, true, e), pmin(e), pmax(e));
    }
  }

  function makeBinop(op, e1, e)
  {
    if (e == null && resumeErrors) return mk(EBinop(op, e1, e), pmin(e1), pmax(e1));
    return switch (expr(e))
    {
      case EBinop(op2, e2, e3):
        var delta = opPriority.get(op) - opPriority.get(op2);
        if (
          delta < 0
          || (delta == 0 && !opRightAssoc.exists(op))
        ) mk(EBinop(op2, makeBinop(op, e1, e2), e3), pmin(e1), pmax(e3)); else mk(EBinop(op, e1, e), pmin(e1), pmax(e));
      case ETernary(e2, e3, e4):
        if (opRightAssoc.exists(op)) mk(EBinop(op, e1, e), pmin(e1), pmax(e)); else mk(ETernary(makeBinop(op, e1, e2), e3, e4), pmin(e1), pmax(e));
      default:
        mk(EBinop(op, e1, e), pmin(e1), pmax(e));
    }
  }

  var inSwitchCase:Bool = false;

  function parseStructure(id)
  {
    #if hscriptPos
    var p1 = tokenMin;
    #end
    return switch (id)
    {
      case "if":
        ensure(TPOpen);
        var cond = parseExpr();
        ensure(TPClose);
        var e1 = parseExpr();
        var e2 = null;
        var semic = false;
        var tk = token();
        if (tk == TSemicolon)
        {
          semic = true;
          tk = token();
        }
        if (Type.enumEq(tk, TId("else"))) e2 = parseExpr();
        else
        {
          push(tk);
          if (semic) push(TSemicolon);
        }
        mk(EIf(cond, e1, e2), p1, (e2 == null) ? tokenMax : pmax(e2));
      case "var", "final":
        var isFinal = (id == "final");
        var ident = getIdent();
        checkName(ident, id);

        if (inSwitchCase)
        {
          // Simply return the expression as the switch case handles `:` and expression parsing.
          mk(isFinal ? EFinal(ident, null, null, null) : EVar(ident, null, null, null), p1, tokenMax);
        }
        else
        {
          var tk = token();
          var t = null;
          if (tk == TDoubleDot && allowTypes)
          {
            t = parseType();
            tk = token();
          }
          var e = null;

          switch (tk)
          {
            case TOp("="):
              e = parseExpr();
            case TOp(_):
              unexpected(tk);
            case TComma | TSemicolon:
              push(tk);
            // Above case should be enough but semicolon is not mandatory after }
            case _ if (t != null):
              push(tk);
            default:
              unexpected(tk);
          }

          if (isFinal) mk(EFinal(ident, t, e, false), p1, (e == null) ? tokenMax : pmax(e));
          else
            mk(EVar(ident, t, e, false), p1, (e == null) ? tokenMax : pmax(e));
        }
      case "static":
        if (inSwitchCase)
        {
          unexpected(TId("static"));
        }
        else
        {
          switch (expr(parseStructure(getIdent())))
          {
            case EVar(id, t, e, _):
              mk(EVar(id, t, e, true), p1, (e == null) ? tokenMax : pmax(e));
            case EFinal(id, t, e, _):
              mk(EFinal(id, t, e, true), p1, (e == null) ? tokenMax : pmax(e));
            default:
              unexpected(TId("static"));
          }
        }
      case "while":
        var econd = parseExpr();
        var e = parseExpr();
        mk(EWhile(econd, e), p1, pmax(e));
      case "do":
        var e = parseExpr();
        var tk = token();
        switch (tk)
        {
          case TId("while"): // Valid
          default:
            unexpected(tk);
        }
        var econd = parseExpr();
        mk(EDoWhile(econd, e), p1, pmax(econd));
      case "for":
        ensure(TPOpen);
        var eit = parseExpr();
        ensure(TPClose);
        var e = parseExpr();
        switch (expr(eit))
        {
          case EBinop("in", ev, eit):
            switch (expr(ev))
            {
              case EIdent(v):
                checkName(v, "for loop variable");
                return mk(EFor(v, eit, e), p1, pmax(e));
              default:
            }
          default:
        }
        mk(EForGen(eit, e), p1, pmax(e));
      case "break":
        mk(EBreak);
      case "continue":
        mk(EContinue);
      case "else":
        unexpected(TId(id));
      case "inline":
        if (!maybe(TId("function"))) unexpected(TId("inline"));
        return parseStructure("function");
      case "function":
        var tk = token();
        var name = null;
        switch (tk)
        {
          case TId(id):
            name = id;
          default:
            push(tk);
        }

        if (name != null) checkName(name, id);

        var inf = parseFunctionDecl();
        mk(EFunction(inf.args, inf.body, name, inf.ret), p1, pmax(inf.body));
      case "return":
        var tk = token();
        push(tk);
        var e = if (tk == TSemicolon) null else parseExpr();
        mk(EReturn(e), p1, if (e == null) tokenMax else pmax(e));
      case "new":
        var a = new Array();
        a.push(getIdent());
        while (true)
        {
          var tk = token();
          switch (tk)
          {
            case TDot:
              a.push(getIdent());
            case TOp("<"):
              if (allowTypes)
              {
                var params = [];
                while (true)
                {
                  params.push(parseType());
                  var t = token();
                  switch (t)
                  {
                    case TComma:
                      continue;
                    case TOp(op) if (op == ">" || op.charCodeAt(0) == ">".code):
                      break;
                    default:
                      unexpected(t);
                      break;
                  }
                }
              }
              else
              {
                unexpected(tk);
              }
            case TPOpen:
              break;
            default:
              unexpected(tk);
              break;
          }
        }
        var args = parseExprList(TPClose);
        mk(ENew(a.join("."), args), p1);
      case "throw":
        var e = parseExpr();
        mk(EThrow(e), p1, pmax(e));
      case "try":
        var catches = [];
        var pmaxCatch:Int = 0;
        function parseCatchExpr()
        {
          ensure(TPOpen);
          var vname = getIdent();
          checkName(vname, "catch");

          ensure(TDoubleDot);
          var t = null;
          t = parseType() ?? null;
          ensure(TPClose);

          var ec = parseExpr();
          catches.push({
            name: vname,
            t: t,
            e: ec
          });
          pmaxCatch = pmax(ec);
        }
        var e = parseExpr();

        // Mandatory catch function.
        ensureToken(TId("catch"));
        parseCatchExpr();

        // Any optional catch expressions.
        while (maybe(TId("catch")))
          parseCatchExpr();

        mk(ETry(e, catches), p1, pmaxCatch);
      case "switch":
        var e = parseExpr();
        var def = null, cases = [];
        var casesToValidate = [];
        var wildcard:Bool = false;
        ensure(TBrOpen);
        while (true)
        {
          var tk = token();
          switch (tk)
          {
            case TId("case"):
              inSwitchCase = true;
              var c = {
                values: [],
                guard: null,
                expr: null
              };
              cases.push(c);
              while (true)
              {
                var e = parseExpr();
                c.values.push(e);

                // Check for case pattern matching.
                switch (expr(e))
                {
                  case EBinop(op, e1, e2):
                    if (op == '=>')
                    {
                      // Pattern matching operator, 2nd expression is the case match.
                      switch (expr(e2))
                      {
                        case EIdent(v):
                          if (['true', 'false'].contains(v))
                          {
                            var match = v == 'true' ? true : false;
                            casesToValidate.push({
                              expr: expr(e1),
                              caseMatch: match,
                              min: pmin(e1),
                              max: pmax(e2)
                            });
                          }
                          else
                          {
                            // Otherwise, we're dealing with a wildcard.
                            wildcard = true;
                          }
                        default:
                      }
                    }
                    else
                    {
                      // The user didn't specify the case matching, so it's automatically true.
                      casesToValidate.push({
                        expr: expr(e),
                        caseMatch: true,
                        min: pmin(e),
                        max: pmax(e)
                      });
                    }
                  case EParent(e2):
                    switch (expr(e2))
                    {
                      case EBinop(_, _, _):
                        // The user didn't specify the case matching, so it's automatically true.
                        casesToValidate.push({
                          expr: expr(e2),
                          caseMatch: true,
                          min: pmin(e),
                          max: pmax(e)
                        });
                      case EIdent('_'):
                        wildcard = true;
                      default:
                    }
                  case EIdent(_), EVar(_), EFinal(_):
                    wildcard = true;
                  default:
                }

                tk = token();
                switch (tk)
                {
                  case TComma:
                    // next expr
                  case TDoubleDot:
                    inSwitchCase = false;
                    break;
                  case TId("if"):
                    ensure(TPOpen);
                    c.guard = parseExpr();
                    ensure(TPClose);
                    ensure(TDoubleDot);
                    break;
                  default:
                    unexpected(tk);
                    break;
                }
              }
              var exprs = [];
              while (true)
              {
                tk = token();
                push(tk);
                switch (tk)
                {
                  case TId("case"), TId("default"), TBrClose:
                    break;
                  case TEof if (resumeErrors):
                    break;
                  default:
                    parseFullExpr(exprs);
                }
              }
              c.expr = if (exprs.length == 1) exprs[0]; else if (exprs.length == 0) mk(
                EBlock([]),
                tokenMin,
                tokenMin
              ); else mk(EBlock(exprs), pmin(exprs[0]), pmax(exprs[exprs.length - 1]));
            case TId("default"):
              if (def != null) unexpected(tk);
              ensure(TDoubleDot);
              var exprs = [];
              while (true)
              {
                tk = token();
                push(tk);
                switch (tk)
                {
                  case TId("case"), TId("default"), TBrClose:
                    break;
                  case TEof if (resumeErrors):
                    break;
                  default:
                    parseFullExpr(exprs);
                }
              }
              def = if (exprs.length == 1) exprs[0]; else if (exprs.length == 0) mk(
                EBlock([]),
                tokenMin,
                tokenMin
              ); else mk(EBlock(exprs), pmin(exprs[0]), pmax(exprs[exprs.length - 1]));
            case TBrClose:
              break;
            default:
              unexpected(tk);
              break;
          }
        }
        if (def == null && !wildcard)
        {
          for (c in casesToValidate)
          {
            var hasMatch:Bool = casesToValidate.findIndex((v) ->
            {
              var isSameExpr:Bool = Tools.switchExprEquals(c.expr, v.expr);
              if (isSameExpr)
              {
                if (c.caseMatch) return v.caseMatch == false;
                else
                  return v.caseMatch == true;
              }
              return false;
            }) != -1;

            if (!hasMatch)
            {
              error(EUnmatchedPattern(!c.caseMatch), c.min, c.max);
            }
          }
        }
        mk(ESwitch(e, cases, def), p1, tokenMax);
      case "cast":
        if (maybe(TPOpen))
        {
          var e = parseExpr();
          var t = null;
          if (allowTypes && maybe(TComma)) t = parseType();
          ensure(TPClose);
          return mk(ECast(e, t), p1, tokenMax);
        }
        else
        {
          var e = parseExpr();
          return mk(ECast(e, null), p1, pmax(e));
        }
      default:
        null;
    }
  }

  function parseExprNext(e1:Expr)
  {
    var tk = token();
    switch (tk)
    {
      case TOp(op):
        if (op == "->")
        {
          // single arg reinterpretation of `f -> e` , `(f) -> e` and `(f:T) -> e`
          switch (expr(e1))
          {
            case EIdent(i), EParent(expr(_) => EIdent(i)):
              var eret = parseExpr();
              return mk(EFunction([{
                name: i
              }], mk(EReturn(eret), pmin(eret))), pmin(e1));
            case ECheckType(expr(_) => EIdent(i), t):
              var eret = parseExpr();
              return mk(EFunction([{
                name: i,
                t: t
              }], mk(EReturn(eret), pmin(eret))), pmin(e1));
            default:
          }
          unexpected(tk);
        }

        if (opPriority.get(op) == -1)
        {
          if (isBlock(e1) || switch (expr(e1))
            {
              case EParent(_):
                true;
              default:
                false;
            })
          {
            push(tk);
            return e1;
          }
          return parseExprNext(mk(EUnop(op, false, e1), pmin(e1)));
        }
        return makeBinop(op, e1, parseExpr());
      case TId(op) if (opPriority.exists(op)):
        return parseExprNext(makeBinop(op, e1, parseExpr()));
      case TDot:
        var field = getIdent();

        if (field == 'code')
        {
          switch (expr(e1))
          {
            case EConst(CString(s, _)):
              if (s.length != 1) error(ECustom('String must be a single UTF8 char'), pmin(e1), pmax(e1));
              return parseExprNext(mk(EConst(CInt(s.charCodeAt(0))), pmin(e1)));
            default:
          }
        }

        return parseExprNext(mk(EField(e1, field), pmin(e1)));
      case TQuestionDot:
        var field:String = getIdent();
        var tmp:String = "__sn_" + (uid++);
        var t:Token = token();
        var ternaryRhs:ExprDef = switch (t)
        {
          case TOp(op) if (opRightAssoc.exists(op)):
            EBinop(op, mk(EField(e1, field), pmin(e1), pmax(e1)), parseExpr());
          case TPOpen:
            ECall(mk(EField(mk(EIdent(tmp), pmin(e1), pmax(e1)), field), pmin(e1)), parseExprList(TPClose));
          default:
            // Token shouldn't be consumed in this case
            push(t);
            EField(mk(EIdent(tmp), pmin(e1), pmax(e1)), field);
        }

        var e:Expr = mk(EBlock([
          mk(EVar(tmp, null, e1)),
          mk(
            ETernary(
              mk(EBinop("==", mk(EIdent(tmp), pmin(e1), pmax(e1)), mk(EIdent("null"))), pmin(e1), pmax(e1)),
              mk(EIdent("null"), pmin(e1), pmax(e1)),
              mk(ternaryRhs, pmin(e1))
            ),
            pmin(e1),
            pmax(e1)
          )
        ]), pmin(e1), pmax(e1));

        return parseExprNext(e);
      case TPOpen:
        return parseExprNext(mk(ECall(e1, parseExprList(TPClose)), pmin(e1)));
      case TBkOpen:
        var e2 = parseExpr();
        ensure(TBkClose);
        return parseExprNext(mk(EArray(e1, e2), pmin(e1)));
      case TQuestion:
        var e2 = parseExpr();
        ensure(TDoubleDot);
        var e3 = parseExpr();
        return mk(ETernary(e1, e2, e3), pmin(e1), pmax(e3));
      default:
        push(tk);
        return e1;
    }
  }

  function parseFunctionArgs()
  {
    var args = new Array();
    var tk = token();
    if (tk != TPClose)
    {
      var done = false;
      while (!done)
      {
        var name = null, opt = false, rest = false;
        switch (tk)
        {
          case TQuestion:
            opt = true;
            tk = token();
          case TOp("..."):
            rest = true;
            tk = token();
          default:
        }
        switch (tk)
        {
          case TId(id):
            name = id;
          default:
            unexpected(tk);
            break;
        }
        checkName(name, "function argument");

        var arg:Argument = {
          name: name
        };
        args.push(arg);
        if (opt) arg.opt = true;
        if (rest) arg.rest = true;
        if (allowTypes)
        {
          if (maybe(TDoubleDot)) arg.t = parseType();
        }
        if (maybe(TOp("="))) arg.value = parseExpr();
        tk = token();
        switch (tk)
        {
          case TComma:
            tk = token();
          case TPClose:
            done = true;
          default:
            unexpected(tk);
        }
      }
    }
    return args;
  }

  function parseFunctionDecl()
  {
    ensure(TPOpen);
    var args = parseFunctionArgs();
    var ret = null;
    if (allowTypes)
    {
      var tk = token();
      if (tk != TDoubleDot) push(tk);
      else
        ret = parseType();
    }
    return {
      args: args,
      ret: ret,
      body: parseExpr()
    };
  }

  function parsePath()
  {
    var path = [getIdent()];
    while (true)
    {
      var t = token();
      if (t != TDot)
      {
        push(t);
        break;
      }
      path.push(getIdent());
    }
    return path;
  }

  function parseType():CType
  {
    var t = token();
    switch (t)
    {
      case TId(v):
        push(t);
        var path = parsePath();
        var params = null;
        t = token();
        switch (t)
        {
          case TOp(op):
            if (op == "<")
            {
              params = [];
              while (true)
              {
                switch (token())
                {
                  case TConst(c):
                    params.push(CTExpr(mk(EConst(c))));
                  case tk:
                    push(tk);
                    params.push(parseType());
                }
                t = token();
                switch (t)
                {
                  case TComma:
                    continue;
                  case TOp(op):
                    if (op == ">") break;
                    if (op.charCodeAt(0) == ">".code)
                    {
                      #if hscriptPos
                      tokens.add({
                        t: TOp(op.substr(1)),
                        min: tokenMax - op.length - 1,
                        max: tokenMax
                      });
                      #else
                      tokens.add(TOp(op.substr(1)));
                      #end
                      break;
                    }
                  default:
                }
                unexpected(t);
                break;
              }
            }
            else push(t);
          default:
            push(t);
        }
        return parseTypeNext(CTPath(path, params));
      case TPOpen:
        var a = token();
        var b = token();

        push(b);
        push(a);

        function withReturn(args)
        {
          switch token()
          { // I think it wouldn't hurt if ensure used enumEq
            case TOp('->'):
            case t:
              unexpected(t);
          }

          return CTFun(args, parseType());
        }

        switch [a, b]
        {
          case [TPClose, _] | [TId(_), TDoubleDot]:
            var args = [for (arg in parseFunctionArgs())
            {
              switch arg.value
              {
                case null:
                case v:
                  error(ECustom('Default values not allowed in function types'), #if hscriptPos v.pmin, v.pmax #else 0, 0 #end);
              }

              CTNamed(arg.name, if (arg.opt) CTOpt(arg.t) else arg.t);
            }];

            return withReturn(args);
          default:
            var t = parseType();
            return switch token()
            {
              case TComma:
                var args = [t];

                while (true)
                {
                  args.push(parseType());
                  if (!maybe(TComma)) break;
                }
                ensure(TPClose);
                withReturn(args);
              case TPClose:
                parseTypeNext(CTParent(t));
              case t:
                unexpected(t);
            }
        }
      case TBrOpen:
        var fields = [];
        var meta = null;
        while (true)
        {
          t = token();

          // Skip modifiers to allow vars in typedefs to be parsed without issues
          // Only handle field access when it gets implemented
          switch (t)
          {
            case TId("public"), TId("private"):
              t = token();
            default:
          }

          switch (t)
          {
            case TBrClose:
              break;
            case TId("var"), TId("final"):
              var isOpt = maybe(TQuestion);
              var name = getIdent();
              ensure(TDoubleDot);
              var type = parseType();
              if (isOpt) type = CTOpt(type);
              if (t.match(TId("final")))
              {
                if (meta == null) meta = [];
                meta.push({
                  name: ":final",
                  params: []
                });
              }
              fields.push({
                name: name,
                t: type,
                meta: meta
              });
              meta = null;
              ensure(TSemicolon);
            case TQuestion:
              var name = getIdent();
              ensure(TDoubleDot);
              fields.push({
                name: name,
                t: CTOpt(parseType()),
                meta: meta
              });
              meta = null;
              t = token();
              switch (t)
              {
                case TComma:
                case TBrClose:
                  break;
                default:
                  unexpected(t);
              }
            case TId(name):
              ensure(TDoubleDot);
              fields.push({
                name: name,
                t: parseType(),
                meta: meta
              });
              t = token();
              switch (t)
              {
                case TComma:
                case TBrClose:
                  break;
                default:
                  unexpected(t);
              }
            case TMeta(name):
              if (meta == null) meta = [];
              meta.push({
                name: name,
                params: parseMetaArgs()
              });
            default:
              unexpected(t);
              break;
          }
        }
        return parseTypeNext(CTAnon(fields));
      default:
        return unexpected(t);
    }
  }

  function parseTypeNext(t:CType)
  {
    var tk = token();
    switch (tk)
    {
      case TOp(op):
        if (op != "->")
        {
          push(tk);
          return t;
        }
      default:
        push(tk);
        return t;
    }
    var t2 = parseType();
    switch (t2)
    {
      case CTFun(args, _):
        args.unshift(t);
        return t2;
      default:
        return CTFun([t], t2);
    }
  }

  function parseExprList(etk)
  {
    var args = new Array();
    var tk = token();
    if (tk == etk) return args;
    push(tk);
    while (true)
    {
      args.push(parseExpr());
      tk = token();
      switch (tk)
      {
        case TComma:
        default:
          if (tk == etk) break;
          unexpected(tk);
          break;
      }
    }
    return args;
  }

  // ------------------------ module -------------------------------

  public function parseModule(content:String, ?origin:String = "hscript", ?position = 0)
  {
    initParser(origin, position);
    input = content;
    readPos = 0;
    allowTypes = true;
    allowMetadata = true;
    allowJSON = true;
    var decls = [];
    while (true)
    {
      var tk = token();
      if (tk == TEof) break;
      push(tk);
      decls.push(parseModuleDecl());
    }

    #if hscript_typer
    PolymodTyperEx.allModules.push({
      decls: decls,
      code: content,
      origin: origin,
    });
    #end

    return decls;
  }

  function parseMetadata():Metadata
  {
    var meta = [];
    while (true)
    {
      var tk = token();
      switch (tk)
      {
        case TMeta(name):
          meta.push({
            name: name,
            params: parseMetaArgs()
          });
        default:
          push(tk);
          break;
      }
    }
    return meta;
  }

  function parseParams()
  {
    if (maybe(TOp("<"))) error(EInvalidOp("Unsupported class type parameters"), currentPos, currentPos);
    return
    {
    };
  }

  function parseModuleDecl():Null<ModuleDecl>
  {
    var meta = parseMetadata();
    var ident = getIdent();
    var isPrivate = false, isExtern = false, isFinal = false;

    while (true)
    {
      switch (ident)
      {
        case "private":
          if (isPrivate) error(EDuplicateAccessModifier("private"), currentPos, currentPos);
          isPrivate = true;
        case "extern":
          if (isExtern) error(EDuplicateAccessModifier("extern"), currentPos, currentPos);
          isExtern = true;
        case "final":
          if (isFinal) error(EDuplicateAccessModifier("final"), currentPos, currentPos);
          isFinal = true;
        default:
          break;
      }
      ident = getIdent();
    }

    for (m in meta)
    {
      if (m.name == ':final')
      {
        isFinal = true;
        break;
      }
    }

    switch (ident)
    {
      case "package":
        #if POLYMOD_STRICT_SYNTAX
        if (!packageSet) packageSet = true;
        else
          error(ECustom("Unknown identifier: package"), currentPos, currentPos); // Throw an error if there was a package already set.
        #end

        var path:Array<String> = [];
        try
        {
          path = parsePath();
          ensure(TSemicolon);
        }
        catch (e)
        {
          path = [];
        }
        return DPackage(path);
      case "import":
        var path = [getIdent()];
        var star = false;
        while (true)
        {
          var t = token();
          if (t != TDot)
          {
            push(t);
            break;
          }
          t = token();
          switch (t)
          {
            case TId(id):
              path.push(id);
            case TOp("*"):
              star = true;
            default:
              unexpected(t);
          }
        }
        var name = null;
        if ((maybe(TId("as")) || maybe(TId("in"))) && !star)
        {
          var t = token();
          switch (t)
          {
            case TId(id):
              name = id;
            default:
              unexpected(t);
          }

          checkName(name, "import alias");
        }
        ensure(TSemicolon);
        return DImport(path, star, name);
      case "using":
        var path = [getIdent()];
        while (true)
        {
          var t = token();
          if (t != TDot)
          {
            push(t);
            break;
          }
          t = token();
          switch (t)
          {
            case TId(id):
              path.push(id);
            default:
              unexpected(t);
          }
        }
        ensure(TSemicolon);
        return DUsing(path);
      case "class":
        var name = getIdent();
        checkName(name, ident, true);

        var params = parseParams();
        var extend = null;
        var implement = [];

        while (true)
        {
          var t = token();
          switch (t)
          {
            case TId("extends"):
              if (extend != null) error(ECustom("Cannot extend several classes"), currentPos, currentPos);
              extend = parseType();
            case TId("implements"):
              implement.push(parseType());
            default:
              push(t);
              break;
          }
        }

        // Ensure this class is allowed to be used.
        checkRequireMeta(meta, name, 'Class');

        var fields = [];
        ensure(TBrOpen);
        while (!maybe(TBrClose))
        {
          var field = parseField();
          for (fld in fields)
          {
            if (fld.name == field.name) error(ECustom('Duplicate field name "${field.name}" in class "${name}"'), currentPos, currentPos);
          }
          fields.push(field);
        }

        return DClass({
          name: name,
          meta: meta,
          params: params,
          extend: extend,
          implement: implement,
          fields: fields,
          isPrivate: isPrivate,
          isExtern: isExtern,
          isFinal: isFinal,

          pkg: [],
          imports: [],
          importsToValidate: [],
          usings: [],
          usingsToValidate: [],
          staticFields: [],
        });
      case "typedef":
        var name = getIdent();
        checkName(name, ident, true);

        var params = parseParams();
        ensureToken(TOp("="));

        var extensions = [];
        if (maybe(TBrOpen))
        {
          while (maybe(TOp(">")))
          {
            extensions.push(parseType());
            maybe(TComma);
          }
          push(TBrOpen);
        }

        var t = parseType();
        return DTypedef({
          name: name,
          meta: meta,
          params: params,
          isPrivate: isPrivate,
          extensions: extensions,
          t: t,
        });
      case "enum":
        var name = getIdent();
        checkName(name, ident, true);

        var params = parseParams();

        var fields = [];
        ensure(TBrOpen);
        while (!maybe(TBrClose))
        {
          var field = parseEnumField();
          for (fld in fields)
          {
            if (fld.name == field.name) error(ECustom('Duplicate field declaration: ${field.name}'), currentPos, currentPos);
          }
          fields.push(field);
          ensure(TSemicolon);
        }

        return DEnum({
          name: name,
          meta: meta,
          params: params,
          isPrivate: isPrivate,
          fields: fields
        });
      case "interface":
        var name = getIdent();
        checkName(name, ident, true);

        var params = parseParams();
        var extend = [];

        while (true)
        {
          var t = token();
          switch (t)
          {
            case TId("extends"):
              extend.push(parseType());
            default:
              push(t);
              break;
          }
        }

        var fields = [];
        ensure(TBrOpen);
        while (!maybe(TBrClose))
        {
          var newField:FieldDecl = parseInterfaceField();

          for (field in fields)
          {
            if (field.name == newField.name)
            {
              error(ECustom('Duplicate field declaration: ${newField.name}'), currentPos, currentPos);
            }
          }
          fields.push(newField);
        }

        return DInterface({
          imports: [],
          importsToValidate: [],
          name: name,
          meta: meta,
          params: params,
          isPrivate: isPrivate,
          extend: extend,
          fields: fields,
          isExtern: isExtern,
          isFinal: isFinal,
          pkg: [],
        });
      case "abstract":
        var name:String = getIdent();

        if (name == "class")
        {
          name = getIdent();
          var params = parseParams();
          var extend = null;
          var implement = [];

          while (true)
          {
            var t = token();
            switch (t)
            {
              case TId("extends"):
                if (extend != null) error(ECustom("Cannot extend several classes"), currentPos, currentPos);
                extend = parseType();
              case TId("implements"):
                implement.push(parseType());
              default:
                push(t);
                break;
            }
          }

          var fields = [];

          ensure(TBrOpen);
          while (!maybe(TBrClose))
          {
            var newField:FieldDecl = parseAbstractField();

            for (field in fields)
            {
              if (field.name == newField.name)
              {
                error(ECustom('Duplicate field declaration: ${newField.name}'), currentPos, currentPos);
              }
            }
            fields.push(newField);
          }
          return DAbstractClass({
            name: name,
            meta: meta,
            params: params,
            extend: extend,
            implement: implement,
            fields: fields,
            isPrivate: isPrivate,
            isExtern: isExtern,
            isFinal: isFinal,

            pkg: [],
            imports: [],
            importsToValidate: [],
            usings: [],
            usingsToValidate: [],
            staticFields: [],
          });
        }
        else
        {
          // No generic abstracts.... yet!
          return null;
        }
      default:
        unexpected(TId(ident));
    }
    return null;
  }

  function stringToModifier(id:String):FieldAccess
  {
    return switch (id)
    {
      case "public":
        APublic;
      case "private":
        APrivate;
      case "override":
        AOverride;
      case "inline":
        AInline;
      case "static":
        AStatic;
      case "dynamic":
        ADynamic;
      case "macro":
        AMacro;
      default:
        null;
    }
  }

  function parseField():Null<FieldDecl>
  {
    var meta = parseMetadata();
    var access = [];
    while (true)
    {
      var id = getIdent();
      var mod = stringToModifier(id);
      if (mod != null)
      {
        if (mod == APublic && access.contains(APrivate))
        {
          error(EConflictingAccessModifier("public"), currentPos, currentPos);
        }
        else if (mod == APrivate && access.contains(APublic))
        {
          error(EConflictingAccessModifier("private"), currentPos, currentPos);
        }
        else if (access.contains(mod))
        {
          error(EDuplicateAccessModifier(id), currentPos, currentPos);
        }
        else
        {
          access.push(mod);
        }
      }
      else
      {
        switch (id)
        {
          case "function":
            if (access.contains(AOverride) && access.contains(AStatic))
            {
              error(EInvalidAccessorCombination(['override', 'static']), currentPos, currentPos);
            }
            else if (access.contains(AFinal) && access.contains(AStatic))
            {
              error(EInvalidAccessorCombination(['final', 'static']), currentPos, currentPos);
            }

            // Default private if there is none specified.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APrivate);

            var name = getIdent();

            checkName(name, id);

            if (access.contains(AStatic) && name == "new") error(ECustom("Invalid modifier: static on constructor"), currentPos, currentPos);

            var inf = parseFunctionDecl();
            maybe(TSemicolon);

            checkRequireMeta(meta, name, 'Function');

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KFunction({
                args: inf.args,
                expr: inf.body,
                ret: inf.ret,
                isdynamic: access.contains(ADynamic),
                isfinal: access.contains(AFinal),
              }),
            };
          case "var", "final":
            var tk = token();

            var name = switch (tk)
            {
              case TId(id):
                id;
              default:
                unexpected(tk);
            };

            if (id == "final")
            {
              if (access.contains(AFinal))
              {
                unexpected(TId("final"));
              }

              if (stringToModifier(name) != null || name == "function")
              {
                access.push(AFinal);
                push(tk);
                continue;
              }
              else if (name == "var")
              {
                error(ECustom('"final var" is not supported, use "final" instead'), currentPos, currentPos);
              }
            }

            checkName(name, id);

            var get = null, set = null;
            if (maybe(TPOpen))
            {
              if (id == "final")
              {
                unexpected(TPOpen);
              }

              get = getIdent();
              ensure(TComma);
              set = getIdent();
              ensure(TPClose);
            }
            var type = maybe(TDoubleDot) ? parseType() : null;
            var expr = maybe(TOp("=")) ? parseExpr() : null;

            if (expr != null)
            {
              if (isBlock(expr)) maybe(TSemicolon);
              else
                ensure(TSemicolon);
            }
            else if (type != null && type.match(CTAnon(_)))
            {
              maybe(TSemicolon);
            }
            else
              ensure(TSemicolon);

            #if POLYMOD_STRICT_SYNTAX
            if (access.contains(AInline) && !access.contains(AStatic))
            {
              error(ECustom('Invalid modifier: inline on non-static variable'), currentPos, currentPos);
            }
            #end

            if (access.contains(AOverride)) error(EInvalidVariableAccessor("override"), currentPos, currentPos);

            if (access.contains(AMacro)) error(EInvalidVariableAccessor("macro"), currentPos, currentPos);

            if (access.contains(ADynamic)) error(EInvalidVariableAccessor("dynamic"), currentPos, currentPos);

            if (access.contains(AAbstract)) error(EInvalidVariableAccessor("abstract"), currentPos, currentPos);

            // Default private if there is none specified.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APrivate);

            checkRequireMeta(meta, name, 'Field');

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KVar({
                get: get,
                set: set,
                type: type,
                expr: expr,
                isfinal: (id == "final")
              }),
            };
          default:
            unexpected(TId(id));
            break;
        }
      }
    }
    return null;
  }

  function parseInterfaceField():Null<FieldDecl>
  {
    var meta = parseMetadata();
    var access = [];
    while (true)
    {
      var id = getIdent();
      var mod = stringToModifier(id);

      if (mod != null)
      {
        // Check for invalid interface modifiers
        if (mod == AOverride || mod == AInline || mod == AMacro || mod == AStatic)
        {
          error(EInvalidInterfaceAccessor(id), currentPos, currentPos);
        }

        if (mod == APublic && access.contains(APrivate))
        {
          error(EConflictingAccessModifier("public"), currentPos, currentPos);
        }
        else if (mod == APrivate && access.contains(APublic))
        {
          error(EConflictingAccessModifier("private"), currentPos, currentPos);
        }
        else if (access.contains(mod))
        {
          error(EDuplicateAccessModifier(id), currentPos, currentPos);
        }
        else
        {
          access.push(mod);
        }
      }
      else
      {
        switch (id)
        {
          case "function":
            // Interface fields default to public.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APublic);

            var name = getIdent();
            checkName(name, id);
            ensure(TPOpen);
            var args = parseFunctionArgs();
            var ret = null;
            if (allowTypes)
            {
              var tk = token();
              if (tk != TDoubleDot) push(tk);
              else
                ret = parseType();
            }
            ensure(TSemicolon);

            checkRequireMeta(meta, name, 'Interface function');

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KFunction({
                args: args,
                expr: null,
                ret: ret,
                isdynamic: access.contains(ADynamic),
                isfinal: access.contains(AFinal),
              }),
            };

          case "var", "final":
            var tk = token();
            var name = switch (tk)
            {
              case TId(n):
                n;
              default:
                unexpected(tk);
            };

            if (id == "final")
            {
              if (access.contains(AFinal))
              {
                unexpected(TId("final"));
              }

              if (stringToModifier(name) != null || name == "function")
              {
                access.push(AFinal);
                push(tk);
                continue;
              }
              else if (name == "var")
              {
                error(ECustom('"final var" is not supported, use "final" instead'), currentPos, currentPos);
              }
            }

            checkName(name, id);

            var get = null, set = null;
            if (maybe(TPOpen))
            {
              if (id == "final")
              {
                unexpected(TPOpen);
              }

              get = getIdent();
              ensure(TComma);
              set = getIdent();
              ensure(TPClose);
            }
            var type = maybe(TDoubleDot) ? parseType() : null;

            if (type != null && type.match(CTAnon(_)))
            {
              maybe(TSemicolon);
            }
            else
              ensure(TSemicolon);

            if (access.contains(ADynamic))
            {
              error(EInvalidVariableAccessor("dynamic"), currentPos, currentPos);
            }

            // Interface fields default to public.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APublic);

            checkRequireMeta(meta, name, 'Field');

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KVar({
                get: get,
                set: set,
                type: type,
                expr: null,
                isfinal: (id == "final")
              }),
            };

          default:
            unexpected(TId(id));
            break;
        }
      }
    }
    return null;
  }

  function parseAbstractField():Null<FieldDecl>
  {
    var meta = parseMetadata();
    var access = [];
    while (true)
    {
      var id = getIdent();
      var mod = stringToModifier(id);
      if (mod != null)
      {
        if (mod == APublic && access.contains(APrivate))
        {
          error(EConflictingAccessModifier("public"), currentPos, currentPos);
        }
        else if (mod == APrivate && access.contains(APublic))
        {
          error(EConflictingAccessModifier("private"), currentPos, currentPos);
        }
        else if (access.contains(mod))
        {
          error(EDuplicateAccessModifier(id), currentPos, currentPos);
        }
        else
        {
          access.push(mod);
        }
      }
      else
      {
        switch (id)
        {
          case "function":
            if (access.contains(AOverride) && access.contains(AStatic))
            {
              error(EInvalidAccessorCombination(['override', 'static']), currentPos, currentPos);
            }

            // Default private if there is none specified.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APrivate);

            var name = getIdent();

            ensure(TPOpen);
            var args = parseFunctionArgs();
            var ret = null;
            var inf = {
              args: args,
              ret: ret,
              body: null
            };
            if (allowTypes)
            {
              var tk = token();
              if (tk != TDoubleDot) push(tk);
              else
                ret = parseType();
            }
            if (!maybe(TSemicolon))
            {
              inf.body = parseExpr();
            }

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KFunction({
                args: inf.args,
                expr: inf.body,
                ret: inf.ret,
                isdynamic: access.contains(ADynamic),
                isfinal: access.contains(AFinal),
              }),
            }
          case "var", "final":
            var name = getIdent();
            var get = null, set = null;
            if (maybe(TPOpen))
            {
              get = getIdent();
              ensure(TComma);
              set = getIdent();
              ensure(TPClose);
            }
            var type = maybe(TDoubleDot) ? parseType() : null;
            var expr = maybe(TOp("=")) ? parseExpr() : null;

            if (expr != null)
            {
              if (isBlock(expr)) maybe(TSemicolon);
              else
                ensure(TSemicolon);
            }
            else if (type != null && type.match(CTAnon(_)))
            {
              maybe(TSemicolon);
            }
            else
              ensure(TSemicolon);

            #if POLYMOD_STRICT_SYNTAX
            if (access.contains(AInline) && !access.contains(AStatic))
            {
              error(ECustom('Invalid modifier: inline on non-static variable'), currentPos, currentPos);
            }
            #end

            if (access.contains(AOverride)) error(EInvalidVariableAccessor("override"), currentPos, currentPos);

            if (access.contains(AMacro)) error(EInvalidVariableAccessor("macro"), currentPos, currentPos);

            if (access.contains(ADynamic)) error(EInvalidVariableAccessor("dynamic"), currentPos, currentPos);

            if (access.contains(AAbstract)) error(EInvalidVariableAccessor("abstract"), currentPos, currentPos);

            // Default private if there is none specified.
            if (!access.contains(APrivate) && !access.contains(APublic)) access.push(APrivate);

            checkRequireMeta(meta, name, 'Field');

            return {
              name: name,
              meta: meta,
              access: access,
              kind: KVar({
                get: get,
                set: set,
                type: type,
                expr: expr,
                isfinal: access.contains(AFinal)
              }),
            };
          default:
            unexpected(TId(id));
            break;
        }
      }
    }
    return null;
  }

  function parseEnumField():EnumFieldDecl
  {
    var name = getIdent();
    checkName(name, "enum field");

    var args = [];
    if (maybe(TPOpen))
    {
      while (!maybe(TPClose))
      {
        if (args.length > 0) ensure(TComma);
        args.push(parseEnumArg());
      }
    }

    return {
      name: name,
      args: args
    };
  }

  function parseEnumArg():EnumArgDecl
  {
    var opt = maybe(TQuestion);
    var name = getIdent();
    checkName(name, "enum field argument");

    var type = null;
    var hasType = opt;
    if (opt) ensure(TDoubleDot);
    else
      hasType = maybe(TDoubleDot);

    if (hasType) type = parseType();

    return {
      name: name,
      type: type,
      opt: opt
    };
  }

  // ------------------------ lexing -------------------------------

  inline function readChar():Int
  {
    return StringTools.fastCodeAt(input, readPos++);
  }

  function readString(until:Int):Const
  {
    var b:StringBuf = new StringBuf();
    var esc:Bool = false;
    var interps:Bool = false;
    var dollar:Bool = false;
    var exprDepth:Int = 0;
    var qt:Array<Bool> = [];
    var old:Int = line;
    #if hscriptPos
    var p1:Int = currentPos - 1;
    #end
    while (true)
    {
      var c:Int = readChar();
      if (StringTools.isEof(c))
      {
        line = old;
        error(EUnterminatedString, p1, p1);
        break;
      }
      if (esc)
      {
        esc = false;
        switch (c)
        {
          case 'n'.code:
            b.addChar('\n'.code);
          case 'r'.code:
            b.addChar('\r'.code);
          case 't'.code:
            b.addChar('\t'.code);
          case '\\'.code:
            b.addChar(c);
          case "'".code, '"'.code:
            // Preserve quote escapes when inside an expression (${...})
            if (exprDepth > 0) b.addChar('\\'.code);
            b.addChar(c);
          case '/'.code:
            if (allowJSON) b.addChar(c)
            else
              invalidChar(c);
          case "u".code:
            if (!allowJSON) invalidChar(c);
            var k:Int = 0;
            for (i in 0...4)
            {
              k <<= 4;
              var char:Int = readChar();
              switch (char)
              {
                case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57: // 0-9
                  k += char - 48;
                case 65, 66, 67, 68, 69, 70: // A-F
                  k += char - 55;
                case 97, 98, 99, 100, 101, 102: // a-f
                  k += char - 87;
                default:
                  if (StringTools.isEof(char))
                  {
                    line = old;
                    error(EUnterminatedString, p1, p1);
                  }
                  invalidChar(char);
              }
            }
            b.addChar(k);
          default:
            invalidChar(c);
        }
      }
      else if (c == '\\'.code) esc = true;
      else
      {
        if (c == until)
        {
          if (!interps || (!qt[exprDepth] && exprDepth == 0)) break;
          qt[exprDepth] = !qt[exprDepth];
        }

        switch (c)
        {
          case '{'.code if (dollar && !qt[exprDepth]):
            qt[++exprDepth] = false;
            dollar = false;
          case '}'.code if (!qt[exprDepth] && exprDepth > 0):
            exprDepth--;
          case '$'.code if (until == "'".code):
            interps = dollar = true;
          case '\n'.code:
            line++;
          default:
            dollar = false;
        }
        b.addChar(c);
      }
    }
    return CString(b.toString(), interps);
  }

  function readRegex():Token
  {
    var buf = new StringBuf();
    var esc = false;
    var oldLine = line;
    #if hscriptPos
    var p1 = tokenMin;
    #end

    while (true)
    {
      var c = readChar();
      if (StringTools.isEof(c) || c == 0)
      {
        line = oldLine;
        error(EUnterminatedString, p1, p1);
        break;
      }

      if (esc)
      {
        esc = false;
        if (c == '/'.code)
        {
          buf.addChar('/'.code);
        }
        else
        {
          buf.addChar('\\'.code);
          buf.addChar(c);
        }
      }
      else if (c == '\\'.code)
      {
        esc = true;
      }
      else if (c == '/'.code)
      {
        break;
      }
      else
      {
        if (c == '\n'.code) line++;
        buf.addChar(c);
      }
    }

    var flagsBuf = new StringBuf();
    while (true)
    {
      var f = readChar();
      if (StringTools.isEof(f) || f == 0 || !idents[f])
      {
        this.char = f;
        break;
      }
      flagsBuf.addChar(f);
    }

    return TRegex(buf.toString(), flagsBuf.toString());
  }

  function interpolate(str:String):Expr
  {
    var b:StringBuf = new StringBuf();
    var parts:Array<Expr> = [];
    var state:InterpState = Literal;
    #if hscriptPos
    var p1:Int = tokenMin;
    #end

    inline function pushBuf(i:Int)
    {
      if (b.length == 0) return;
      parts.push(mk(EConst(CString(b.toString())), p1 + i - b.length, p1 + i));
      b = new StringBuf();
    }

    inline function pushBufId(i:Int)
    {
      parts.push(mk(EIdent(b.toString()), p1 + i - b.length, p1 + i));
      b = new StringBuf();
    }

    for (i in 0...str.length)
    {
      var c:Int = StringTools.fastCodeAt(str, i);
      switch (state)
      {
        case Literal:
          if (c == '$'.code)
          {
            pushBuf(i);
            state = Interp;
            continue;
          }
        case Interp:
          if (c == '{'.code)
          {
            state = Expr(1);
            continue;
          }
          else if (idents[c])
          {
            state = Ident;
          }
          else
          {
            state = Literal;
            if (c != '$'.code)
            {
              b.addChar('$'.code);
            }
          }
        case Expr(depth, quoteChar):
          if (c == '"'.code || c == "'".code)
          {
            if (quoteChar == null)
            {
              quoteChar = c;
            }
            else if (quoteChar == c)
            {
              quoteChar = null;
            }

            state = Expr(depth, quoteChar);
          }

          if (quoteChar == null)
          {
            if (c == '{'.code)
            {
              state = Expr(depth + 1);
              continue;
            }
            else if (c == '}'.code)
            {
              if (depth-- > 1)
              {
                state = Expr(depth);
                continue;
              }

              if (b.length == 0)
              {
                error(ECustom('Expression cannot be empty'), p1 + i, p1 + i);
              }

              var oldInput:String = input;
              var oldPreprocStack:Array<
                {r:Bool}> = preprocStack.copy();
              var oldPos:Int = readPos;
              var oldOffset:Int = offset;
              var oldTokenMin:Int = tokenMin;
              var oldTokenMax:Int = tokenMax;

              // Unlike readString, we don't care if we find a nested interpolated string
              // we just assume parseString will recursively take care of it instead.
              var e:Expr = parseString(b.toString() #if hscriptPos, origin, p1 + i - b.length #end);
              if (!(expr(e).match(EIdent(_)) || expr(e).match(EParent(_))))
              {
                e = mk(EParent(e), pmin(e), pmax(e));
              }
              parts.push(e);

              input = oldInput;
              preprocStack = oldPreprocStack;
              readPos = oldPos;
              offset = oldOffset;
              #if hscriptPos
              tokenMin = oldTokenMin;
              tokenMax = oldTokenMax;
              #end
              char = -1;

              b = new StringBuf();
              state = Literal;
              continue;
            }
          }
        case Ident:
          if (!idents[c])
          {
            pushBufId(i);
            if (c == '$'.code)
            {
              state = Interp;
              continue;
            }
            state = Literal;
          }
      }
      b.addChar(c);
    }

    switch (state)
    {
      case Literal:
        pushBuf(str.length);
      case Interp:
        b.addChar('$'.code);
        pushBuf(str.length);
      case Expr(_, _):
        error(EUnterminatedString, p1 + str.length, p1 + str.length);
      case Ident:
        pushBufId(str.length);
    }

    if (parts.length == 0) return mk(EConst(CString(str)));

    function hasStringLiteral(e:Expr):Bool
    {
      switch (expr(e))
      {
        case EParent(e):
          return hasStringLiteral(e);
        case EBlock(exprs):
          for (e in exprs)
          {
            if (hasStringLiteral(e)) return true;
          }
          return false;
        case EBinop(_, e1, e2):
          return hasStringLiteral(e1) || hasStringLiteral(e2);
        case EConst(CString(_, _)):
          return true;
        default:
          return false;
      }
    }

    var foundString:Bool = hasStringLiteral(parts[0]);
    var result:Expr = parts[0];
    for (i in 1...parts.length)
    {
      var e:Expr = parts[i];
      if (!foundString && hasStringLiteral(e))
      {
        foundString = true;
      }
      result = makeBinop('+', result, e);
    }
    if (!foundString)
    {
      // This is both pmin because an empty string's start and end position are the same.
      result = makeBinop('+', mk(EConst(CString('')), pmin(result), pmin(result)), result);
    }

    return result;
  }

  function token()
  {
  #if hscriptPos
  var t = tokens.pop();
  if (t != null)
  {
    tokenMin = t.min;
    tokenMax = t.max;
    return t.t;
  }
  oldTokenMin = tokenMin;
  oldTokenMax = tokenMax;
  tokenMin = (this.char < 0) ? currentPos : currentPos - 1;
  var t = _token();
  tokenMax = (this.char < 0) ? currentPos - 1 : currentPos - 2;
  return t;
  } function _token()

  {
  #else
  if (!tokens.isEmpty()) return tokens.pop();
  #end
    var char;
    if (this.char < 0) char = readChar();
    else
    {
      char = this.char;
      this.char = -1;
    }
    while (true)
    {
      if (StringTools.isEof(char))
      {
        this.char = char;
        return TEof;
      }
      switch (char)
      {
        case 0:
          return TEof;
        case 32, 9, 13: // space, tab, CR
          #if hscriptPos
          tokenMin++;
          #end
        case 10:
          line++; // LF
          #if hscriptPos
          tokenMin++;
          #end
        case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57: // 0...9
          var n = (char - 48) * 1.0;
          var exp = 0.;
          while (true)
          {
            char = readChar();
            exp *= 10;
            switch (char)
            {
              case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57:
                n = n * 10 + (char - 48);
              case "e".code, "E".code:
                var tk = token();
                var pow:Null<Int> = null;
                switch (tk)
                {
                  case TConst(CInt(e)):
                    pow = e;
                  case TOp("-"):
                    tk = token();
                    switch (tk)
                    {
                      case TConst(CInt(e)):
                        pow = -e;
                      default:
                        push(tk);
                    }
                  default:
                    push(tk);
                }
                if (pow == null) invalidChar(char);
                if (exp == 0) exp = 10;
                return TConst(CFloat((Math.pow(10, pow) / exp) * n * 10));
              case ".".code:
                if (exp > 0)
                {
                  // in case of '0...'
                  if (exp == 10 && readChar() == ".".code)
                  {
                    push(TOp("..."));
                    var i = Std.int(n);
                    return TConst((i == n) ? CInt(i) : CFloat(n));
                  }
                  invalidChar(char);
                }
                exp = 1.;
              case "x".code:
                if (n > 0 || exp > 0) invalidChar(char);
                // read hexa
                var n = 0;
                while (true)
                {
                  char = readChar();
                  switch (char)
                  {
                    case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57: // 0-9
                      n = (n << 4) + char - 48;
                    case 65, 66, 67, 68, 69, 70: // A-F
                      n = (n << 4) + (char - 55);
                    case 97, 98, 99, 100, 101, 102: // a-f
                      n = (n << 4) + (char - 87);
                    default:
                      this.char = char;
                      return TConst(CInt(n));
                  }
                }
              case '_'.code:
                char = readChar();
                if (char < '0'.code || char > '9'.code) unexpected(TId('_')); // Throw an error if the seperator doesn't separate another number.
                else readPos--; // Move the position back as the while loop will make the char be re-read again.
              default:
                this.char = char;
                var i = Std.int(n);
                return TConst((exp > 0) ? CFloat(n * 10 / exp) : ((i == n) ? CInt(i) : CFloat(n)));
            }
          }
        case ";".code:
          return TSemicolon;
        case "(".code:
          return TPOpen;
        case ")".code:
          return TPClose;
        case ",".code:
          return TComma;
        case ".".code:
          char = readChar();
          switch (char)
          {
            case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57:
              var n = char - 48;
              var exp = 1;
              while (true)
              {
                char = readChar();
                exp *= 10;
                switch (char)
                {
                  case 48, 49, 50, 51, 52, 53, 54, 55, 56, 57:
                    n = n * 10 + (char - 48);
                  default:
                    this.char = char;
                    return TConst(CFloat(n / exp));
                }
              }
            case ".".code:
              char = readChar();
              if (char != ".".code) invalidChar(char);
              return TOp("...");
            default:
              this.char = char;
              return TDot;
          }
        case "{".code:
          return TBrOpen;
        case "}".code:
          return TBrClose;
        case "[".code:
          return TBkOpen;
        case "]".code:
          return TBkClose;
        case "'".code, '"'.code:
          return TConst(readString(char));
        case "?".code:
          char = readChar();
          if (char == ".".code) return TQuestionDot;
          if (char == "?".code)
          {
            char = readChar();
            if (char == "=".code) return TOp("??" + "=");
            return TOp("??");
          }
          this.char = char;
          return TQuestion;
        case ":".code:
          return TDoubleDot;
        case '='.code:
          char = readChar();
          if (char == '='.code) return TOp("==");
          else if (char == '>'.code) return TOp("=>");
          this.char = char;
          return TOp("=");
        case '@'.code:
          char = readChar();
          if (idents[char] || char == ':'.code)
          {
            var id = String.fromCharCode(char);
            while (true)
            {
              char = readChar();
              if (!idents[char])
              {
                this.char = char;
                return TMeta(id);
              }
              id += String.fromCharCode(char);
            }
          }
          invalidChar(char);
        case '#'.code:
          char = readChar();
          if (idents[char])
          {
            var id = String.fromCharCode(char);
            while (true)
            {
              char = readChar();
              if (!idents[char])
              {
                this.char = char;
                return preprocess(id);
              }
              id += String.fromCharCode(char);
            }
          }
          invalidChar(char);
        case '~'.code:
          var next = readChar();
          if (next == '/'.code)
          {
            return readRegex();
          }
          this.char = next;
          return TOp("~");
        default:
          if (ops[char])
          {
            var op = String.fromCharCode(char);
            while (true)
            {
              char = readChar();
              if (StringTools.isEof(char)) char = 0;
              if (!ops[char])
              {
                this.char = char;
                if (inSwitchCase && op == '|') return TComma; // In switch case handle | as a ,
                return TOp(op);
              }
              var pop = op;
              op += String.fromCharCode(char);
              if (!opPriority.exists(op) && opPriority.exists(pop))
              {
                if (op == "//" || op == "/*") return tokenComment(op, char);
                this.char = char;
                return TOp(pop);
              }
            }
          }
          if (idents[char])
          {
            var id = String.fromCharCode(char);
            while (true)
            {
              char = readChar();
              if (StringTools.isEof(char)) char = 0;
              if (!idents[char] && (!preprocessing || char != '.'.code))
              {
                this.char = char;
                return TId(id);
              }
              id += String.fromCharCode(char);
            }
          }
          invalidChar(char);
      }
      char = readChar();
    }
    return null;
  }

  function preprocValue(id:String):Dynamic
  {
    return preprocessorValues.get(id);
  }

  var preprocStack:Array<
    {r:Bool}>;
  var preprocessing:Bool;

  function parsePreproCond():Expr
  {
    preprocessing = true;
    var tk:Token = token();
    var result:Expr = switch (tk)
    {
      case TPOpen:
        push(TPOpen);
        parseExpr();
      case TId(id):
        mk(EIdent(id), tokenMin, tokenMax);
      case TOp("!"):
        mk(EUnop("!", true, parsePreproCond()), tokenMin, tokenMax);
      default:
        preprocessing = false;
        unexpected(tk);
    }
    preprocessing = false;
    return result;
  }

  public inline function evalPreproValue(e:Expr)
  {
    return switch (expr(e))
    {
      case EIdent(id):
        id;
      case EConst(CString(str, _)):
        str;
      case EConst(CInt(num)):
        Std.string(num);
      case EConst(CFloat(num)):
        Std.string(num);
      default:
        null;
    }
  }

  public function evalPreproCond(e:Expr)
  {
    switch (expr(e))
    {
      case EIdent(id):
        return preprocValue(id) != null;
      case EUnop("!", _, e):
        return !evalPreproCond(e);
      case EParent(e):
        return evalPreproCond(e);
      case EBinop(op, e1, e2):
        var value1 = evalPreproValue(e1);
        var value2 = evalPreproValue(e2);

        return switch (op)
        {
          case "&&": evalPreproCond(e1) && evalPreproCond(e2);
          case "||": evalPreproCond(e1) || evalPreproCond(e2);
          case ">=":
            (preprocValue(value1) ?? value1) >= (preprocValue(value2) ?? value2);
          case ">":
            (preprocValue(value1) ?? value1) > (preprocValue(value2) ?? value2);
          case "<=":
            (preprocValue(value1) ?? value1) <= (preprocValue(value2) ?? value2);
          case "<":
            (preprocValue(value1) ?? value1) < (preprocValue(value2) ?? value2);
          case "==":
            (preprocValue(value1) ?? value1) == (preprocValue(value2) ?? value2);
          case "!=":
            (preprocValue(value1) ?? value1) != (preprocValue(value2) ?? value2);
          default:
            error(EInvalidPreprocessor("Invalid operator " + op), currentPos, currentPos);
            return false;
        }
      default:
        error(EInvalidPreprocessor("Can't eval " + expr(e).getName()), currentPos, currentPos);
        return false;
    }
  }

  function preprocess(id:String):Token
  {
    switch (id)
    {
      case "if":
        var e = parsePreproCond();
        if (evalPreproCond(e))
        {
          preprocStack.push({
            r: true
          });
          return token();
        }
        preprocStack.push({
          r: false
        });
        skipTokens();
        return token();
      case "else", "elseif" if (preprocStack.length > 0):
        if (preprocStack[preprocStack.length - 1].r)
        {
          preprocStack[preprocStack.length - 1].r = false;
          skipTokens();
          return id == 'else' ? token() : preprocess('if');
        }
        else if (id == "else")
        {
          preprocStack.pop();
          preprocStack.push({
            r: true
          });
          return token();
        }
        else
        {
          // elseif
          preprocStack.pop();
          return preprocess("if");
        }
      case "end" if (preprocStack.length > 0):
        preprocStack.pop();
        return token();
      default:
        return TPrepro(id);
    }
  }

  function skipTokens()
  {
    var spos = preprocStack.length - 1;
    var obj = preprocStack[spos];
    var pos = currentPos;
    while (true)
    {
      var tk = token();
      if (preprocStack[spos] != obj)
      {
        push(tk);
        break;
      }

      if (tk == TEof) error(EInvalidPreprocessor("Unclosed"), pos, pos);
    }
  }

  function tokenComment(op:String, char:Int)
  {
    var c = op.charCodeAt(1);
    if (c == '/'.code)
    { // comment
      while (char != '\r'.code && char != '\n'.code)
      {
        char = readChar();
        if (StringTools.isEof(char)) break;
      }
      this.char = char;
      return token();
    }
    if (c == '*'.code)
    {/* comment */
      var old = line;
      if (op == "/**/")
      {
        this.char = char;
        return token();
      }
      while (true)
      {
        while (char != '*'.code)
        {
          if (char == '\n'.code) line++;
          char = readChar();
          if (StringTools.isEof(char))
          {
            line = old;
            error(EUnterminatedComment, tokenMin, tokenMin);
            break;
          }
        }
        char = readChar();
        if (StringTools.isEof(char))
        {
          line = old;
          error(EUnterminatedComment, tokenMin, tokenMin);
          break;
        }
        if (char == '/'.code) break;
      }
      return token();
    }
    this.char = char;
    return TOp(op);
  }

  function constString(c)
  {
    return switch (c)
    {
      case CInt(v):
        Std.string(v);
      case CFloat(f):
        Std.string(f);
      case CString(s):
        s; // TODO : escape + quote
    }
  }

  function tokenString(t)
  {
    return switch (t)
    {
      case TEof:
        "<eof>";
      case TConst(c):
        constString(c);
      case TId(s):
        s;
      case TOp(s):
        s;
      case TPOpen:
        "(";
      case TPClose:
        ")";
      case TBrOpen:
        "{";
      case TBrClose:
        "}";
      case TDot:
        ".";
      case TQuestionDot:
        "?.";
      case TComma:
        ",";
      case TSemicolon:
        ";";
      case TBkOpen:
        "[";
      case TBkClose:
        "]";
      case TQuestion:
        "?";
      case TDoubleDot:
        ":";
      case TMeta(id):
        "@" + id;
      case TPrepro(id):
        "#" + id;
      case TRegex(r, opt):
        "~/" + r + "/" + opt;
    }
  }

  static function get_preprocessorValues()
  {
    if (preprocessorValues == null) preprocessorValues = DefineUtil.getDefines();
    return preprocessorValues;
  }

  public static function resetPreprocessorValues():Void
  {
    preprocessorValues = null;
  }
}
