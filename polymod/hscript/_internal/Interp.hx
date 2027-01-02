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

import haxe.Constraints.IMap;
import haxe.PosInfos;
import polymod.hscript._internal.Expr;
import polymod.util.ThreadSafety.SafeMap;
import polymod.util.Util;

using Lambda;
using StringTools;

private class Stop
{
  public static final SBreak:Stop = new Stop();
  public static final SContinue:Stop = new Stop();
  public static final SReturn:Stop = new Stop();

  function new() {}
}

/**
 * Based on code by Ian Harrigan
 * @see https://github.com/ianharrigan/hscript-ex
 */
@:access(polymod.hscript._internal.PolymodAbstractScriptClass)
@:access(polymod.hscript._internal.PolymodScriptClass)
@:access(polymod.hscript._internal.PolymodEnum)
class Interp
{
  private var _proxy:PolymodAbstractScriptClass = null;
  var _classDeclOverride:ClassDecl = null;
  var targetCls:Class<Dynamic>;

  private static var _scriptClassImports:SafeMap<Array<ClassImport>> = new SafeMap<Array<ClassImport>>();
  private static var _scriptClassUsings:SafeMap<Array<ClassImport>> = new SafeMap<Array<ClassImport>>();
  private static var _scriptClassDescriptors:SafeMap<ClassDecl> = new SafeMap<ClassDecl>();

  /**
   * The origin each scripted class was parsed from, like `hscriptClass(scripts/foo.hxc)`.
   */
  public static final scriptClassOrigins:Map<String, String> = new Map<String, String>();
  private static var _scriptEnumDescriptors:SafeMap<EnumDecl> = new SafeMap<EnumDecl>();
  private static var _scriptTypedefs:Map<String, Bool> = new Map<String, Bool>();

  /**
   * Changes when the registry changes.
   * Compare with the lookup stamp to ensure any local chaches stay up-to-date.
   */
  public static var registryStamp:Int = 0;
  public static var nullSafeAccess:Bool = false;

  var _plainIds:Map<String, Bool> = new Map<String, Bool>();
  var _plainDecl:Null<ClassDecl> = null;
  var _missedPaths:Map<String, Bool> = new Map<String, Bool>();
  var _enumIdents:Map<String, Dynamic> = new Map<String, Dynamic>();
  var _enumNames:Map<String, Array<String>> = new Map<String, Array<String>>();
  var _lookupStamp:Int = -1;

  inline function freshLookups():Void
  {
    if (_lookupStamp != registryStamp)
    {
      _lookupStamp = registryStamp;
      _plainIds.clear();
      _missedPaths.clear();
      _enumIdents.clear();
      _enumNames.clear();
    }
  }

  function startsAtValue(e:Expr):Bool
  {
    var at:Expr = e;
    while (true)
    {
      switch (Tools.expr(at))
      {
        case EField(sub, _):
          at = sub;
        case EIdent(id):
          if (id == "this" || id == "super") return true;
          if (locals.exists(id) || variables.exists(id)) return true;
          @:privateAccess
          return _proxy != null && _proxy.findVar(id, true) != null;
        default:
          return true;
      }
    }
    return false;
  }

  static var _scriptInterfaceDescriptors:SafeMap<InterfaceDecl> = new SafeMap<InterfaceDecl>();

  static var allowMetadataControlList:SafeMap<ClassAccessControl> = new SafeMap<ClassAccessControl>();
  static var accessMetadataControlList:SafeMap<ClassAccessControl> = new SafeMap<ClassAccessControl>();

  static var _scriptPersistentFields:SafeMap<Map<String, Dynamic>> = new SafeMap<Map<String, Dynamic>>();

  static var _staticFieldsListCache:SafeMap<Array<String>> = new SafeMap<Array<String>>();

  static var _staticFieldDeclCache:SafeMap<FieldDecl> = new SafeMap<FieldDecl>();

  static var _classDeclUsingCache:SafeMap<Map<String, PolymodScriptClass.StaticExtensionDispatcher>> = new SafeMap<Map<String, PolymodScriptClass.StaticExtensionDispatcher>>();

  static var _deprecatedTypes:SafeMap<String> = new SafeMap<String>();
  static var _deprecatedFields:SafeMap<Map<String, String>> = new SafeMap<Map<String, String>>();

  var _cachedDeprecatedTypes:Array<String> = [];
  var _cachedDeprecatedFields:Map<String, Array<String>> = [];

  var _propTrack:Map<String, Bool> = [];

  static var defaultVariables:Map<String, Dynamic>;

  public var variables:Map<String, Dynamic>;
  public var functions:Map<String, Dynamic>;
  var currentFunction:Null<String> = null;
  var locals:Map<String, LocalVar>;
  var binops:Map<String, Expr->Expr->Dynamic>;
  var unops:Map<String, Expr->Bool->Dynamic>;
  var depth:Int;
  var inTry:Bool;
  var declared:Array<{n:String, old:LocalVar}>;
  var returnValue:Dynamic;
  #if hscriptPos
  var curExpr:Expr;
  #end
  var inSwitchBinop:Bool = false;
  var inSwitchCase:Bool = false;
  var curSwitchBinopValue:Null<Dynamic>;

  var inPrivateAccess:Bool = false;
  var inNoPrivateAccess:Bool = false;

  var inBypassAccessor:Bool = false;

  function getClassDecl():Null<ClassDecl>
  {
    if (_classDeclOverride != null)
    {
      return _classDeclOverride;
    }
    else if (_proxy != null)
    {
      return _proxy._c;
    }
    else
    {
      return null;
    }
  }

  function getClassFullyQualifiedName():Null<String>
  {
    if (_proxy == null)
    {
      var clsDecl = getClassDecl() ?? return null;
      return Util.getFullyQualifiedName(clsDecl);
    }

    return _proxy.fullyQualifiedName;
  }

  public function new(targetCls:Class<Dynamic>,
    proxy:PolymodAbstractScriptClass)
  {
    locals = new Map();
    declared = [];
    depth = 0;
    inTry = false;
    resetVariables();
    functions = new Map<String, Dynamic>();
    initOps();
    _proxy = proxy;
    this.targetCls = targetCls;
  }

  function cnew(cl:String, args:Array<Dynamic>):Dynamic
  {
    if (defaultVariables.exists(cl))
    {
      return Type.createInstance(defaultVariables.get(cl), args);
    }

    function tryBuildClass(clsRef:PolymodStaticClassReference, args:Array<Dynamic>):Null<Dynamic>
    {
      checkTypeForDeprecation(clsRef.getFullyQualifiedName());
      if (!inPrivateAccess && clsRef.cls != getClassDecl() && !clsRef.canInstantiate)
      {
        error(EPrivateConstructor(clsRef.cls.name));
        return null;
      }
      return clsRef.instantiate(args);
    }

    // Try to retrieve a scripted class with this name in the base package.
    var clsRef = PolymodStaticClassReference.tryBuild(cl);
    if (clsRef != null) return tryBuildClass(clsRef, args);

    if (getClassDecl() != null)
    {
      // Try to retrieve a scripted class with this name in the same package.
      if (getClassDecl().pkg != null && getClassDecl().pkg.length > 0)
      {
        var localClassId = getClassDecl().pkg.join('.') + '.' + cl;
        var clsRef = PolymodStaticClassReference.tryBuild(localClassId);
        if (clsRef != null) return tryBuildClass(clsRef, args);
      }

      if (getClassDecl().imports != null && getClassDecl().imports.exists(cl))
      {
        var importedClass:ClassImport = getClassDecl().imports.get(cl);
        var clsRef = PolymodStaticClassReference.tryBuild(importedClass.fullPath);
        if (clsRef != null) return tryBuildClass(clsRef, args);

        // Importing a blacklisted module creates an import with a `null` class, so we check for that here.
        // Ignore importedClass.enm as enums cannot be instantiated.
        var abs = importedClass.abs;
        if (abs != null)
        {
          try
          {
            return abs.instantiate(args);
          }
          catch (e)
          {
            error(EInvalidModule(importedClass.fullPath));
          }
        }

        var cls = importedClass.cls;
        if (cls != null)
        {
          return Type.createInstance(cls, args);
        }

        error(EBlacklistedModule(importedClass.fullPath));
      }
    }

    // resolve via dotted path
    if (!PolymodScriptClass.interfaceImpls.exists(cl))
    {
      var ref = resolveDottedPath(cl);
      if (ref is Class)
      {
        return Type.createInstance(ref, args);
      }
      else if (ref is PolymodStaticAbstractReference)
      {
        try
        {
          return ref.instantiate(args);
        }
        catch (e)
        {
          error(EInvalidModule(cl));
        }
      }
      else if (ref is PolymodStaticClassReference)
      {
        return tryBuildClass(ref, args);
      }
    }

    error(EInvalidModule(cl));

    return null;
  }

  private var _nextCallObject:Dynamic = null;

  /**
   * Call a given function on a given target with the given arguments.
   * @param target The object to call the function on.
   *   If null, defaults to `this`.
   * @param fun The function to call.
   * @param args The arguments to apply to that function.
   * @return The result of the function call.
   */
  function call(target:Dynamic, fun:Dynamic, args:Array<Dynamic>):Null<Dynamic>
  {
    // Calling fn() in hscript won't resolve an object first. Thus, we need to change it to use this.fn() instead.
    if (target == null && _nextCallObject != null)
    {
      target = _nextCallObject;
    }

    if (fun == null)
    {
      error(EInvalidAccess(fun));
    }

    if (target != null && target == _proxy)
    {
      // If we are calling this.fn(), special handling is needed to prevent the local scope from being destroyed.
      // By checking `target == _proxy`, we handle BOTH fn() and this.fn().
      // super.fn() is exempt since it is not scripted.
      return callThis(fun, args);
    }
    else
    {
      try
      {
        var result = Reflect.callMethod(target, fun, args);
        _nextCallObject = null;
        return result;
      }
      catch (e:Dynamic)
      {
        _nextCallObject = null;

        if (Std.isOfType(e, Error))
        {
          throw e;
        }
        return error(EScriptCallThrow(e));
      }
      return null;
    }
  }

  function tryUsingFallback(o:Dynamic, f:String, args:Array<Dynamic>):Dynamic
  {
    if (o is PolymodEnum.PolymodEnumValue)
    {
      var v = cast(o, PolymodEnum.PolymodEnumValue);
      var usingFunction = PolymodScriptClass.resolveUsingFunction(v.parentEnum.usingFunctionsCache, f, o);
      if (usingFunction != null)
      {
        return usingFunction([o].concat(args));
      }
      return null;
    }

    var usingFunction:Null<Array<Dynamic>->Dynamic> = null;
    @:privateAccess
    if (_proxy != null)
    {
      usingFunction = PolymodScriptClass.resolveUsingFunction(_proxy._cachedUsingFunctions, f, o);
    }

    if (usingFunction == null && _classDeclOverride != null)
    {
      var usingFuncs:Map<String, PolymodScriptClass.StaticExtensionDispatcher> = [];
      PolymodScriptClass.buildExtensionFunctionCache(_classDeclOverride, usingFuncs);

      usingFunction = PolymodScriptClass.resolveUsingFunction(usingFuncs, f, o);
    }

    if (usingFunction != null) return usingFunction([o].concat(args));
    return null;
  }

  function hasUsingFallback(o:Dynamic, f:String):Bool
  {
    if (o is PolymodEnum.PolymodEnumValue)
    {
      var v = cast(o, PolymodEnum.PolymodEnumValue);
      return PolymodScriptClass.resolveUsingFunction(v.parentEnum.usingFunctionsCache, f, o) != null;
    }

    @:privateAccess
    if (_proxy != null && PolymodScriptClass.resolveUsingFunction(_proxy._cachedUsingFunctions, f, o) != null)
      return true;

    if (_classDeclOverride != null)
    {
      var usingFuncs:Map<String, PolymodScriptClass.StaticExtensionDispatcher> = [];
      PolymodScriptClass.buildExtensionFunctionCache(_classDeclOverride, usingFuncs);

      return PolymodScriptClass.resolveUsingFunction(usingFuncs, f, o) != null;
    }
    return false;
  }

  /**
   * Note to self: Calls to `this.xyz()` will have the type of `o` as `polymod.hscript.PolymodScriptClass`.
   * Calls to `super.xyz()` will have the type of `o` as `stage.ScriptedStage`.
   */
  function fcall(o:Dynamic, f:String, args:Array<Dynamic>):Dynamic
  {
    // OVERRIDE CHANGE: Custom logic to handle super calls to prevent infinite recursion
    if (_proxy != null && o == _proxy.superClass && !Std.isOfType(o, PolymodScriptClass))
    {
      return fcall_super(o, f, args);
    }

    #if POLYMOD_STRICT_SYNTAX
    if (!checkPrivateAccess(o, f))
    {
      error(EPrivateField(f));
      return null;
    }
    #end

    // Check for script class blacklisted fields.
    var oScriptCls:Null<String> = Util.getScriptClassName(o);
    if (isBlacklistedScriptField(oScriptCls, f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    checkTypeForDeprecation(oScriptCls);
    checkFieldForDeprecation(oScriptCls, f);

    if (f == "new" && (o is Class || o is PolymodStaticClassReference))
    {
      var clsName = o is Class ? Type.getClassName(o) : cast(o, PolymodStaticClassReference).getFullyQualifiedName();
      return error(EInvalidConstructorCall(clsName));
    }

    if (Std.isOfType(o, PolymodStaticAbstractReference))
    {
      return fcall_staticAbstract(o, f, args);
    }
    else if (Std.isOfType(o, PolymodStaticClassReference))
    {
      return fcall_staticClass(o, f, args);
    }
    else if (Std.isOfType(o, PolymodScriptClass))
    {
      _nextCallObject = null;
      var proxy:PolymodScriptClass = cast(o, PolymodScriptClass);
      if (!proxy.hasFunction(f) && hasUsingFallback(o, f)) return tryUsingFallback(o, f, args);
      return proxy.callFunction(f, args);
    }
    else if (Std.isOfType(o, PolymodEnum))
    {
      if (hasUsingFallback(o, f)) return tryUsingFallback(o, f, args);
    }

    // Common path (native function on a native object).
    var err:Null<Error> = null;
    var func:Null<Dynamic> = null;
    try
    {
      func = get(o, f);
    }
    catch (e:Error)
    {
      err = e;
      func = null;
    }
    if (func != null)
    {
      return call(o, func, args);
    }

    // Check if we are calling a function of a static extension.
    if (hasUsingFallback(o, f)) return tryUsingFallback(o, f, args);

    if (isHScriptedClass(o) && o.scriptCall != null)
    {
      // This is a scripted class!
      // We should try to call the function on the scripted class.
      // If it doesn't exist, `asc.callFunction()` will handle generating an error message.
      return o.scriptCall(f, args);
    }

    // Handle niche fallbacks in their own function.
    return fcall_fallback(o, f, args, err);
  }

  /**
   * Call a super-function of an object.
   */
  @:noInline function fcall_super(o:Dynamic, f:String, args:Array<Dynamic>):Dynamic
  {
    if (_proxy.findSuperFunction(f) == null && hasUsingFallback(o, f))
    {
      return tryUsingFallback(o, f, args);
    }

    // Check blacklist
    var oCls:String = Util.getTypeNameOf(o);
    if (PolymodScriptClass.blacklistedInstanceFieldsOf(oCls)?.contains(f))
    {
      return error(EBlacklistedField(f));
    }

    // Force call super function.
    return o.scriptCallSuper(f, args);
  }

  /**
   * Call a static function of an abstract.
   */
  @:noInline function fcall_staticAbstract(object:Dynamic, func:String, args:Array<Dynamic>):Dynamic
  {
    var ref:PolymodStaticAbstractReference = cast(object, PolymodStaticAbstractReference);
    try
    {
      ref.getField(func);
    }
    catch (e:Dynamic)
    {
      if (hasUsingFallback(object, func)) return tryUsingFallback(object, func, args);
    }
    return ref.callFunction(func, args);
  }

  /**
   * Call a function of a static class reference.
   */
  @:noInline function fcall_staticClass(object:Dynamic, func:String, args:Array<Dynamic>):Dynamic
  {
    var ref:PolymodStaticClassReference = cast(object, PolymodStaticClassReference);
    if (!PolymodScriptClass.hasScriptClassStaticFunction(ref.getFullyQualifiedName(), func))
    {
      if (hasUsingFallback(object, func)) return tryUsingFallback(object, func, args);
    }
    return ref.callFunction(func, args);
  }

  /**
   * Handle calling `.bind()` on a function to make a new function with pre-filled arguments.
   */
  @:noInline function fcall_bind(object:Dynamic, args:Array<Dynamic>):Dynamic
  {
    return Reflect.makeVarArgs((bindArgs:Array<Dynamic>) ->
    {
      var newArgs:Array<Dynamic> = buildBindArgs(args, bindArgs);
      return Reflect.callMethod(null, object, newArgs.concat(bindArgs));
    });
  }

  /**
   * Perform special fallback behavior for when `fcall()` doesn't find a function to call.
   */
  @:noInline function fcall_fallback(o:Dynamic, f:String, args:Array<Dynamic>, err:Null<Error>):Dynamic
  {
    #if html5
    // HTML5-specific function handling!
    if (Std.isOfType(o, Array))
    {
      switch (f)
      {
        case 'copy':
          return (cast o : Array<Dynamic>).copy();
        case 'insert':
          if (args.length >= 2)
          {
            (cast o : Array<Dynamic>).insert(Std.int(args[0]), args[1]);
            return null;
          }
        case 'resize':
          if (args.length >= 1)
          {
            (cast o : Array<Dynamic>).resize(Std.int(args[0]));
            return null;
          }
        case 'iterator':
          return (cast o : Array<Dynamic>).iterator();
        case 'keyValueIterator':
          return (cast o : Array<Dynamic>).keyValueIterator();
        default:
      }
    }

    if (o == Math)
    {
      switch (f)
      {
        case 'isNaN':
          return args.length == 0 ? true : Math.isNaN(cast args[0]);
        case 'isFinite':
          return args.length > 0 && Math.isFinite(cast args[0]);
        default:
      }
    }

    // Workaround for an HTML5-specific issue.
    // https://github.com/HaxeFoundation/haxe/issues/11298
    if (f == 'contains')
    {
      return get(o, 'includes');
    }
    // For web: remove is inlined so we have to use something else.
    else if (f == 'remove')
    {
      @:privateAccess
      return HxOverrides.remove(cast o, args[0]);
    }
    #end

    // Functions natively don't have the .bind() function, so we have to do them here.
    if (f == 'bind' && Reflect.isFunction(o))
    {
      return fcall_bind(o, args);
    }


    // Throw a different error if the object is a scripted class vs a native class.
    if (isHScriptedClass(o))
    {
      return error(EInvalidScriptedFnAccess(f));
    }
    else
    {
      // Re-throw the original error captured during `get()`.
      if (err != null) throw err;

      // Throw an error for a missing function.
      return error(EInvalidAccess(f));
    }
  }

  /**
   * @param oScriptCls The scripted class name to check.
   * @param field The field of the scripted class to check.
   * @return Whether the field of the script class is blacklisted.
   */
  function isBlacklistedScriptField(oScriptCls:Null<String>, field:String):Bool
  {
    if (oScriptCls == null) return false;

    return (PolymodScriptClass.blacklistedScriptClassStaticFields.get(oScriptCls)?.contains(field) ?? false)
      || (PolymodScriptClass.blacklistedScriptClassInstanceFields.get(oScriptCls)?.contains(field) ?? false);
  }

  /**
   * Call a given function on the current proxy with the given arguments.
   * Ensures that the local scope is not destroyed.
   * @param fun The function to call.
   * @param args The arguments to apply to that function.
   * @return The result of the function call.
   */
  function callThis(fun:Dynamic, args:Array<Dynamic>):Dynamic
  {
    // If we are calling this.fn(), special handling is needed to prevent the local scope from being destroyed.
    // Store the local scope.
    var capturedLocals = this.locals;
    var capturedDeclared = this.declared;
    var capturedDepth = this.depth;

    this.depth++;

    // Call the function.
    try
    {
      var result = Reflect.callMethod(_proxy, fun, args);

      // Restore the local scope.
      this.locals = capturedLocals;
      this.declared = capturedDeclared;
      this.depth = capturedDepth;

      return result;
    }
    catch (e:Dynamic)
    {
      // Restore the local scope.
      this.locals = capturedLocals;
      this.declared = capturedDeclared;
      this.depth = capturedDepth;

      if (Std.isOfType(e, Error))
      {
        throw e;
      }

      return error(EScriptCallThrow(e));
    }
  }

  /**
   * Call a static function of a scripted class.
   * @param clsName The full classpath of the scripted class.
   * @param fnName The name of the function to call.
   * @param args The arguments to pass to the function.
   * @param rethrow If true, an error thrown by the function is passed on to the caller instead of being reported here.
   * @return The return value of the function.
   */
  public function callScriptClassStaticFunction(clsName:String, fnName:String, args:Array<Dynamic> = null, rethrow:Bool = false):Null<Dynamic>
  {
    // For functions listScriptClasses and scriptInit, we want to return the needed values without much checking.
    if (fnName == "listScriptClasses")
    {
      return PolymodScriptClass.listScriptClassesExtending(clsName);
    }

    if (fnName == "scriptInit")
    {
      args = args ?? [];

      if (args.length < 1)
      {
        error(EInvalidArgCount(" for function 'scriptInit'", 1, args.length));
      }

      var clsToInit:String = Std.string(args.shift());
      var clsRef = PolymodStaticClassReference.tryBuild(clsToInit);

      if (clsRef == null)
      {
        Polymod.error(
          SCRIPT_RUNTIME_EXCEPTION,
          'Could not construct instance of scripted class ($clsToInit extends ' + clsName + ')\nUnknown error building class reference'
        );
        return null;
      }

      try
      {
        var result = clsRef.instantiate(args);
        if (result == null)
        {
          Polymod.error(
            SCRIPT_RUNTIME_EXCEPTION,
            'Could not construct instance of scripted class ($clsToInit extends ' + clsName + '):\nUnknown error instantiating class'
          );
          return null;
        }

        return result;
      }
      catch (error)
      {
        var callStack:String = polymod.util.Util.fetchCallStack();

        Polymod.error(
          SCRIPT_RUNTIME_EXCEPTION,
          'An uncaught exception was thrown while constructing an instance of scripted class ($clsToInit extends ' + clsName + '):\n$error\n$callStack',
          SCRIPT_RUNTIME
        );
        return null;
      }
    }

    #if POLYMOD_CPPIA
    if (!_scriptClassDescriptors.exists(clsName))
    {
      var cppia = PolymodCppiaClassReference.tryBuildCppia(clsName);
      if (cppia != null) return cppia.callFunction(fnName, args ?? []);
    }
    #end

    var fn:Null<FunctionDecl> = null;
    var imports:Map<String, ClassImport> = [];

    var cls:Null<ClassDecl> = _scriptClassDescriptors.get(clsName);
    if (cls != null)
    {
      imports = cls.imports;

      // TODO: Optimize with a cache?
      for (f in cls.staticFields)
      {
        if (f.name == fnName)
        {
          switch (f.kind)
          {
            case KFunction(func):
              fn = func;
            case _:
          }
        }
      }
    }
    else
    {
      Polymod.error(SCRIPTED_CLASS_NOT_REGISTERED, 'Scripted class $clsName has not been defined.', SCRIPT_RUNTIME);
      return null;
    }

    if (fn != null)
    {
      // Populate function arguments.

      var previousClassDecl = _classDeclOverride;
      this._classDeclOverride = cls;

      var result:Dynamic = null;
      try
      {
        if (fn.isdynamic)
        {
          var prefixedName = '$clsName#$fnName';
          if (this.functions.exists(prefixedName))
          {
            result = Reflect.callMethod(this, this.functions.get(prefixedName), args);
          }
          else
          {
            result = this.executeFunction(fn, fnName, args);
          }
        }
        else
        {
          result = this.executeFunction(fn, fnName, args);
        }
      }
      catch (err:Expr.Error)
      {
        this._classDeclOverride = previousClassDecl;
        if (rethrow) throw err;

        PolymodScriptClass.reportError(err, clsName, fnName);
        // A script error occurred while executing the script function.
        // Purge the function from the cache so it is not called again.
        // purgeStaticFunction(clsName, fnName);
        return null;
      }
      catch (error)
      {
        this._classDeclOverride = previousClassDecl;
        if (rethrow) throw error;

        var callStack:String = polymod.util.Util.fetchCallStack();

        Polymod.error(
          SCRIPT_RUNTIME_EXCEPTION,
          'An uncaught exception was thrown while calling scripted static function "$clsName#$fnName()":\n$error\n$callStack',
          SCRIPT_RUNTIME
        );
        return null;
      }

      this._classDeclOverride = previousClassDecl;
      return result;
    }
    else
    {
      Polymod.error(
        SCRIPT_RUNTIME_EXCEPTION,
        'Error while calling static function ${clsName}.${fnName}(): EInvalidAccess' + '\n' + 'Static function "${fnName}" does not exist! Define it or call the correct function.',
        SCRIPT_RUNTIME
      );
      return null;
    }
  }

  /**
   * Whether the given name is a valid type name (starts with an uppercase letter).
   */
  static inline function isTypeName(name:String):Bool
  {
    var c:Null<Int> = name.charCodeAt(0);
    return c != null && c >= 'A'.code && c <= 'Z'.code;
  }

  /**
   * Given a class declaration, fetches all fields with the `@:unreflective` metadata and adds it to the script class blacklist.
   * @param cls The class declaration.
   */
  static function registerScriptClassBlacklist(cls:ClassDecl):Void
  {
    var clsName:String = Util.getFullyQualifiedName(cls);
    if (cls.meta.length > 0 && cls.meta.findIndex((m) -> return m.name == ':unreflective') != -1)
    {
      Polymod.blacklistScriptClassImport(clsName);
    }

    // Filter fields to see which have the `@:unreflective` metadata.
    var staticFields:Array<String> = [for (field in cls.staticFields.filter((f) -> f.meta.length > 0 && f.meta.findIndex((m) -> return m.name == ':unreflective') != -1)) field.name];
    var instanceFields:Array<String> = [for (field in cls.fields.filter((f) -> f.meta.length > 0 && f.meta.findIndex((m) -> return m.name == ':unreflective') != -1)) field.name];

    if (staticFields.length > 0)
      Polymod.blacklistScriptClassStaticFields(clsName, staticFields);

    if (instanceFields.length > 0)
      Polymod.blacklistScriptClassInstanceFields(clsName, instanceFields);
  }

  static function registerDeprecatedFields(path:String):Void
  {
    if (Interp.findScriptClassDescriptor(path) != null)
    {
      var decl:ClassDecl = Interp.findScriptClassDescriptor(path);

      var deprecatedClassMeta = decl.meta.find((m) -> m.name == ':deprecated');
      if (deprecatedClassMeta != null)
      {
        var message:String = Printer.toString(deprecatedClassMeta.params[0]);
        _deprecatedTypes.set(path, message);
      }

      for (field in decl.fields.concat(decl.staticFields))
      {
        var deprecatedMeta = field.meta.find((m) -> m.name == ':deprecated');
        if (deprecatedMeta != null)
        {
          var message:String = Printer.toString(deprecatedMeta.params[0]);
          var fields:Map<String, String> = _deprecatedFields.get(path) ?? [];

          fields.set(field.name, message);
          _deprecatedFields.set(path, fields);
        }
      }
    }
    else if (Interp.findScriptInterfaceDescriptor(path) != null)
    {
      var decl:InterfaceDecl = Interp.findScriptInterfaceDescriptor(path);

      var deprecatedClassMeta = decl.meta.find((m) -> m.name == ':deprecated');
      if (deprecatedClassMeta != null)
      {
        var message:String = Printer.toString(deprecatedClassMeta.params[0]);
        _deprecatedTypes.set(path, message);
      }

      for (field in decl.fields)
      {
        var deprecatedMeta = field.meta.find((m) -> m.name == ':deprecated');
        if (deprecatedMeta != null)
        {
          var message:String = Printer.toString(deprecatedMeta.params[0]);
          var fields:Map<String, String> = _deprecatedFields.get(path) ?? [];

          fields.set(field.name, message);
          _deprecatedFields.set(path, fields);
        }
      }
    }
    else if (_scriptEnumDescriptors.exists(path))
    {
      var decl:EnumDecl = _scriptEnumDescriptors.get(path);

      var deprecatedClassMeta = decl.meta.find((m) -> m.name == ':deprecated');
      if (deprecatedClassMeta != null)
      {
        var message:String = Printer.toString(deprecatedClassMeta.params[0]);
        _deprecatedTypes.set(path, message);
      }
    }
  }
  static function registerScriptClass(c:ClassDecl)
  {
    var name = Util.getFullyQualifiedName(c);

    if (checkDuplicate(name)) return;

    Polymod.debug('Registering scripted class $name');
    _scriptClassDescriptors.set(name, c);
    registryStamp++;
    registerDeprecatedFields(name);
  }

  static function registerScriptInterface(i:InterfaceDecl)
  {
    var name:String = i.name;
    if (i.pkg != null && i.pkg.length > 0)
    {
      name = i.pkg.join('.') + '.' + i.name;
    }

    if (checkDuplicate(name)) return;

    Polymod.debug('Registering scripted interface $name');
    _scriptInterfaceDescriptors.set(name, i);
    registryStamp++;
    registerDeprecatedFields(name);
  }

  static function registerScriptEnum(e:EnumDecl)
  {
    var name = e.name;
    if (e.pkg != null)
    {
      name = e.pkg.join(".") + "." + name;
    }

    if (checkDuplicate(name)) return;

    Polymod.debug('Registering scripted enum $name');
    _scriptEnumDescriptors.set(name, e);
    registryStamp++;
    registerDeprecatedFields(name);
  }

  static function checkDuplicate(name:String):Bool
  {
    var foundType:String = null;

    if (_scriptClassDescriptors.exists(name))
    {
      foundType = "scripted class";
    }
    else if (_scriptInterfaceDescriptors.exists(name) || PolymodScriptClass.interfaceImpls.exists(name))
    {
      foundType = "scripted interface";
    }
    else if (_scriptEnumDescriptors.exists(name))
    {
      foundType = "enum";
    }

    if (foundType != null)
    {
      Polymod.error(
        SCRIPTED_CLASS_ALREADY_REGISTERED,
        'A $foundType with the fully qualified name "$name" has already been defined. Please change the name or the package to ensure uniqueness.',
        SCRIPT_RUNTIME
      );
      return true;
    }

    return false;
  }

  private static function registerImportForPackage(pkg:Null<Array<String>>, imp:ClassImport, isUsing:Bool = false)
  {
    var impFilePkg:String = pkg?.join(".") ?? "";
    var map:SafeMap<Array<ClassImport>> = isUsing ? _scriptClassUsings : _scriptClassImports;

    if (!map.exists(impFilePkg))
    {
      map.set(impFilePkg, []);
    }

    map.get(impFilePkg).push(imp);
  }

  public static function findScriptClassDescriptor(name:String)
  {
    return _scriptClassDescriptors.get(name);
  }

  public static function findScriptInterfaceDescriptor(name:String)
  {
    return _scriptInterfaceDescriptors.get(name);
  }

  private function resetVariables()
  {
    variables = new Map<String, Dynamic>();

    if (defaultVariables == null)
    {
      defaultVariables = new Map<String, Dynamic>();
      defaultVariables.set("null", null);
      defaultVariables.set("true", true);
      defaultVariables.set("false", false);
      defaultVariables.set("trace", Reflect.makeVarArgs(function(el)
      {
        var inf = posInfos();
        var v = el.shift();
        if (el.length > 0) inf.customParams = el;
        haxe.Log.trace(Std.string(v), inf);
      }));

      defaultVariables.set("Math", #if hl polymod.hscript._internal.HLWrapperMacro.HLMath #else Math #end);
      defaultVariables.set("Std", #if hl polymod.hscript._internal.HLWrapperMacro.HLStd #else Std #end);

      defaultVariables.set("Array", Array);
      defaultVariables.set("Bool", Bool);
      defaultVariables.set("Dynamic", Dynamic);
      defaultVariables.set("Float", Float);
      defaultVariables.set("Int", Int);
      defaultVariables.set("String", String);
    }
  }

  public function storePersistentStaticFields():Void
  {
    for (key => decl in _scriptClassDescriptors)
    {
      var persistentFields:Null<Map<String, Dynamic>> = null;

      var persistentFieldDecls:Array<FieldDecl> = decl.staticFields.filter((f) -> f.meta.length > 0 && (f.meta.findIndex((m) -> m.name == ':persistent') != -1));
      for (field in persistentFieldDecls)
      {
        switch (field.kind)
        {
          case KVar(v):
            if (v.set != null && (v.set == 'never' || v.set == 'set' && v.get != null && v.get == 'get') && field.meta.findIndex((m) -> m.name == ':isVar') == -1)
              continue;

            // Getting the static field with getScriptClassStaticField can call the initializer for unaccessed fields.
            // If this throws an error, it can cause other values to not be saved.

            // Read the stored value directly.
            var prefixedName:String = '$key#${field.name}';
            if (!this.variables.exists(prefixedName)) continue;

            persistentFields ??= new Map<String, Dynamic>();
            persistentFields.set(field.name, this.variables.get(prefixedName));
          default:
            // Don't save functions.
        }
      }

      if (persistentFields != null)
        _scriptPersistentFields.set(key, persistentFields);
    }
  }

  public function clearScriptClassDescriptors():Void
  {
    // Save all static fields with the @:persistent metadata.
    storePersistentStaticFields();

    // Clear the script class descriptors.
    _scriptClassDescriptors.clear();
    _staticFieldsListCache.clear();
    _staticFieldDeclCache.clear();
    scriptClassOrigins.clear();
    registryStamp++;

    _cachedDeprecatedTypes = [];
    _cachedDeprecatedFields = [];

    _deprecatedTypes.clear();
    _deprecatedFields.clear();

    _classDeclUsingCache.clear();

    // We clear this field so it later re-generates when validating imports.
    @:privateAccess
    PolymodScriptClass._scriptClassesByPackage = null;

    // This needs to be cleared since the scripted interface data could be outdated. Will be later re-populated.
    @:privateAccess
    {
      PolymodScriptClass._classesExtendingInterfaces?.clear();
      PolymodScriptClass._classesExtendingInterfaces = null;
    }

    // Do this first since scripted interfaces are checked through their scripted decls.
    PolymodStaticInterfaceReference.clearScriptedInterfaces();
    _scriptInterfaceDescriptors.clear();
    registryStamp++;

    // Clear the script enums.
    PolymodEnum.clearScriptedEnums();
    _scriptEnumDescriptors.clear();
    _scriptTypedefs.clear();
    registryStamp++;


    // Also clear the imports from the import.hx files.
    _scriptClassImports.clear();
    _scriptClassUsings.clear();

    // Also destroy local variable scope.
    this.resetVariables();
  }

  public function posInfos():PosInfos
  {
    #if hscriptPos
    if (curExpr != null) return cast {
      fileName: curExpr.origin,
      lineNumber: curExpr.line
    };
    #end
    return cast {
      fileName: "hscript",
      lineNumber: 0
    };
  }

  public function reloadPersistentStaticFields():Void
  {
    for (key => fieldVal in _scriptPersistentFields)
    {
      if (!_scriptClassDescriptors.exists(key))
        continue;

      var decl:ClassDecl = _scriptClassDescriptors.get(key);
      for (name => v in fieldVal)
      {
        var persistentField:Null<FieldDecl> = decl.staticFields.find((f) -> f.name == name && (f.meta.findIndex((m) -> m.name == ':persistent') != -1));
        if (persistentField != null)
        {
          // Save the field value, we manually set the variables map to avoid calling accessors.
          this.variables.set('$key#$name', v);
        }
      }
    }
    _scriptPersistentFields.clear();
  }

  /**
   * Perform a platform-independent check to convert an expression value to a boolean.
   *
   * @param value A script value used in a boolean condition.
   * @return `true` only if `value` is... :true:...
   *   `false` for any other values (including strings, numbers, etc).
   */
  static inline function isTrue(value:Dynamic):Bool
  {
    return (value is Bool) && (value : Bool);
  }

  function initOps():Void
  {
    var me = this;
    binops = new Map();
    binops.set("+", function(e1, e2) return me.expr(e1) + me.expr(e2));
    binops.set("-", function(e1, e2) return me.expr(e1) - me.expr(e2));
    binops.set("*", function(e1, e2) return me.expr(e1) * me.expr(e2));
    binops.set("/", function(e1, e2) return me.expr(e1) / me.expr(e2));
    binops.set("%", function(e1, e2) return me.expr(e1) % me.expr(e2));
    binops.set("&", function(e1, e2) return me.expr(e1) & me.expr(e2));
    binops.set("|", function(e1, e2) return me.expr(e1) | me.expr(e2));
    binops.set("^", function(e1, e2) return me.expr(e1) ^ me.expr(e2));
    binops.set("<<", function(e1, e2) return me.expr(e1) << me.expr(e2));
    binops.set(">>", function(e1, e2) return me.expr(e1) >> me.expr(e2));
    binops.set(">>>", function(e1, e2) return me.expr(e1) >>> me.expr(e2));
    binops.set("==", function(e1, e2) return me.expr(e1) == me.expr(e2));
    binops.set("!=", function(e1, e2) return me.expr(e1) != me.expr(e2));
    binops.set(">=", function(e1, e2) return me.expr(e1) >= me.expr(e2));
    binops.set("<=", function(e1, e2) return me.expr(e1) <= me.expr(e2));
    binops.set(">", function(e1, e2) return me.expr(e1) > me.expr(e2));
    binops.set("<", function(e1, e2) return me.expr(e1) < me.expr(e2));
    binops.set("||", function(e1, e2) return isTrue(me.expr(e1)) || isTrue(me.expr(e2)));
    binops.set("&&", function(e1, e2) return isTrue(me.expr(e1)) && isTrue(me.expr(e2)));
    binops.set("=", assign);
    binops.set("...", function(e1, e2) return new IntIterator(me.expr(e1), me.expr(e2)));
    binops.set("is", function(e1, e2) return PolymodScriptClass.isOfType(me.expr(e1), me.expr(e2))); // We use a special Std.isOfType to fix scripted classes.
    binops.set("??", function(e1, e2) return me.expr(e1) ?? me.expr(e2));
    assignOp("+=", function(v1:Dynamic, v2:Dynamic) return v1 + v2);
    assignOp("-=", function(v1:Float, v2:Float) return v1 - v2);
    assignOp("*=", function(v1:Float, v2:Float) return v1 * v2);
    assignOp("/=", function(v1:Float, v2:Float) return v1 / v2);
    assignOp("%=", function(v1:Float, v2:Float) return v1 % v2);
    assignOp("&=", function(v1, v2) return v1 & v2);
    assignOp("|=", function(v1, v2) return v1 | v2);
    assignOp("^=", function(v1, v2) return v1 ^ v2);
    assignOp("<<=", function(v1, v2) return v1 << v2);
    assignOp(">>=", function(v1, v2) return v1 >> v2);
    assignOp(">>>=", function(v1, v2) return v1 >>> v2);
    assignOp("??" + "=", function(v1, v2) return v1 ?? v2);

    unops = new Map();
    unops.set('!', function(e, _) return !isTrue(expr(e)));
    unops.set('-', function(e, _) return -expr(e));
    unops.set('~', function(e, _) return ~expr(e));
    unops.set('++', function(e, prefix) return increment(e, prefix, 1));
    unops.set('--', function(e, prefix) return increment(e, prefix, -1));
    @:privateAccess
    unops.set('...', function(e, _) return new haxe.Rest(expr(e)));
  }

  function setVar(id:String, v:Dynamic):Dynamic
  {
    if (_proxy != null && _proxy.superHasField(id))
    {
      if (Std.isOfType(_proxy.superClass, PolymodScriptClass))
      {
        var superClass:PolymodAbstractScriptClass = cast(_proxy.superClass, PolymodScriptClass);
        superClass.inBypassAccessor = inBypassAccessor;
        superClass.calledFromClass = true;
        return superClass.fieldWrite(id, v);
      }
      else
      {
        set(_proxy.superClass, id, v);
        return v;
      }
    }

    if (_proxy != null && _proxy.fieldExists(id) || variables.exists(id))
    {
      // Fallback to setting in local scope.
      variables.set(id, v);
      return v;
    }

    error(EUnknownVariable(id));
    return null;
  }

  /**
   * Initializes function arguments within the interpreter scope.
   *
   * @param fn The function declaration to extract arguments from.
   * @param args The arguments to pass to the function.
   * @param name The function's name
   * @param declarePrevious Whether to store overriden values in the local scope, so that those can be restored later.
   */
  public function setFunctionValues(fn:Null<FunctionDecl>, ?args:Array<Dynamic>, name:String = "Unknown", declarePrevious:Bool = true):Void
  {
    if (fn == null) return;

    if (fn.args[fn.args.length - 1]?.rest)
    {
      var restArgs:Array<Dynamic> = [];
      for (i in fn.args.length - 1...args.length)
      {
        var restArg = args[i];

        // Add the list for if the user used an array as their rest arg.
        if (restArg is Array)
        {
          restArgs = restArgs.concat(cast restArg);
        }
        else
        {
          restArgs.push(cast restArg);
        }
      }
      for (i in fn.args.length - 1...args.length) args.pop();
      args.push(restArgs);
    }

    validateArgumentCount(fn.args, args, name);

    var i = 0;
    for (a in fn.args)
    {
      var value:Dynamic = null;

      // Uses the passed value if provided and not null, if not fall back to the default value defined in the function argument.
      if (args != null && i < args.length && args[i] != null)
      {
        value = args[i];
      }
      else if (a.value != null)
      {
        value = this.exprWithType(a.value, a.t);
      }

      if (declarePrevious)
      {
        this.declared.push({ n: a.name, old: this.locals.get(a.name) });
      }
      this.locals.set(a.name, { r: value });
      i++;
    }
  }

  function assign(e1:Expr, e2:Expr):Dynamic
  {
    validateAssignment(e2); // Make sure the value is valid
    return assignValue(e1, expr(e2));
  }

  function assignValue(e1:Expr, v:Dynamic, _abstractInlineAssign:Bool = false):Null<Dynamic>
  {
    switch (Tools.expr(e1))
    {
      case EIdent(id):
        // Make sure setting superclass fields directly works.
        // Also ensures property functions are accounted for.
        if (_proxy != null)
        {
          if (_proxy.superHasField(id))
          {
            if (Std.isOfType(_proxy.superClass, PolymodScriptClass))
            {
              var superClass:PolymodAbstractScriptClass = cast(_proxy.superClass, PolymodScriptClass);
              superClass.inBypassAccessor = inBypassAccessor;
              superClass.calledFromClass = true;
              return superClass.fieldWrite(id, v);
            }

            // Check dat blacklist
            if (PolymodScriptClass.blacklistedInstanceFieldsOf(Util.getTypeNameOf(_proxy.superClass)).contains(id))
            {
              return error(EBlacklistedField(id));
            }

            // Directly assign the value.
            // This is needed because `assignValue` may sometimes be called from the constructor.
            PolymodAbstractScriptClass.setClassObjectField(_proxy.superClass, id, v, inBypassAccessor, true);
            return v;
          }
          else
          {
            @:privateAccess
            {
              var decl = _proxy.findVar(id);

              if (decl != null)
              {
                switch (decl.set)
                {
                  case "set" if (!inBypassAccessor):
                    // Allow assigning to "null" only for local fields.
                    final setName = 'set_$id';
                    if (_propTrack.exists(setName))
                    {
                      switch (decl.get)
                      {
                        case 'get':
                          var field = _proxy.findField(id);
                          var hasIsVar = false;
                          for (m in field?.meta ?? [])
                          {
                            if (m.name == ':isVar')
                            {
                              hasIsVar = true;
                              break;
                            }
                          }
                          if (!hasIsVar) return error(EPropVarNotReal(id));
                        default:
                      }
                    }
                    else
                    {
                      _propTrack.set(setName, true);
                      var out = _proxy.callFunction(setName, [v]);
                      _propTrack.remove(setName);
                      return (out == null) ? v : out;
                    }

                  case "never":
                    error(EInvalidPropSet(id));
                    return null;

                  case "null":
                    // If the property setter is "null", it can only be assigned on local fields.
                    // Thankfully, this is a local field!
                    // So we can just fallthrough to the default case.
                }

                if ((decl.isfinal ?? false) && decl.expr != null)
                {
                  error(EInvalidFinalSet(id));
                  return null;
                }
              }
              else
              {
                var fnDecl = _proxy.findFunction(id);
                if (fnDecl != null)
                {
                  if (fnDecl.isdynamic)
                  {
                    if (!Reflect.isFunction(v))
                    {
                      error(EInvalidAccess(id));
                      return null;
                    }

                    this.functions.set(id, v);
                    return v;
                  }
                  else
                  {
                    error(EInvalidAccess(id));
                    return null;
                  }
                }
              }
            }
          }
        }

        if (getClassDecl() != null)
        {
          var importedClass:ClassImport = getClassDecl().imports.get(id);
          if (importedClass != null && importedClass.field)
          {
            var path:Array<String> = importedClass.fullPath.split('.');
            var ref:Dynamic = importedClass.cls;
            if (ref == null) ref = importedClass.enm;
            if (ref == null) ref = importedClass.abs;
            if (ref == null) ref = PolymodStaticClassReference.tryBuild(importedClass.pkg.join('.'));
            if (ref != null)
            {
              if (ref is PolymodStaticClassReference && assignPrivateStaticSet(cast(ref, PolymodStaticClassReference).getFullyQualifiedName(), id, v)) return v;
              return set(ref, path[path.length - 1], v);
            }
          }
        }

        var l = locals.get(id);
        if (l != null && l.isfinal && l.r != null)
        {
          return error(EInvalidFinalSet(id));
        }

        if (l == null)
        {
          // Check if we're assigning the value of a static field inside the class itself.
          // We check inside here to make sure we aren't overriding a local variable.
          var fullClassName:String = getClassFullyQualifiedName();
          if (PolymodScriptClass.hasScriptClassStaticField(fullClassName, id))
          {
            if (assignPrivateStaticSet(fullClassName, id, v)) return v;

            return PolymodScriptClass.setScriptClassStaticField(fullClassName, id, v, inBypassAccessor);
          }

          // Fallback to just setting the var.
          setVar(id, v);
        }
        else
        {
          if (l.isstatic)
          {
            var fullName = '${getClassFullyQualifiedName()}#${this.currentFunction}#$id';
            PolymodScriptClass.scriptInterp.variables.set(fullName, v);
          }

          l.r = v;
        }
      case EField(e0, id):
        // Make sure setting superclass fields works when using this.
        // Also ensures property functions are accounted for.
        switch (Tools.expr(e0))
        {
          case EIdent(id0):
            if (id0 == "this")
            {
              if (_proxy != null && _proxy.superHasField(id))
              {
                if (Std.isOfType(_proxy.superClass, PolymodScriptClass))
                {
                  var superClass:PolymodAbstractScriptClass = cast(_proxy.superClass, PolymodScriptClass);
                  superClass.inBypassAccessor = inBypassAccessor;
                  superClass.calledFromClass = true;
                  return superClass.fieldWrite(id, v);
                }

                // Check dat blacklist
                if (PolymodScriptClass.blacklistedInstanceFieldsOf(Util.getTypeNameOf(_proxy.superClass)).contains(id))
                {
                  return error(EBlacklistedField(id));
                }

                // Directly assign the value.
                // This is needed because `assignValue` may sometimes be called from the constructor.
                PolymodAbstractScriptClass.setClassObjectField(_proxy.superClass, id, v, inBypassAccessor, true);
                return v;
              }
            }
          default:
            // Do nothing
        }

        var ref = fieldTarget(e0);
        if (ref is PolymodStaticClassReference)
        {
          var fullClassName = cast(ref, PolymodStaticClassReference).getFullyQualifiedName();

          if (assignPrivateStaticSet(fullClassName, id, v)) return v;
        }

        // Fallback to field set
        v = set(ref, id, v);
      case EArray(e, index):
        var arr:Dynamic = expr(e);
        var index:Dynamic = expr(index);
        if (isMap(arr))
        {
          setMapValue(arr, index, v);
        }
        else
        {
          arr[index] = v;
        }

      default:
        if (!_abstractInlineAssign)
        {
          error(EInvalidOp("="));
        }
    }
    return v;
  }

  function assignPrivateStaticSet(fullClassName:String, id:String, v:Dynamic):Bool
  {
    if (inSuperChain(fullClassName))
    {
      var fieldDecl = getScriptClassStaticFieldDecl(fullClassName, id);
      if (fieldDecl != null)
      {
        switch (fieldDecl.kind)
        {
          case KVar(vDecl):
            if (vDecl.set == "null")
            {
              PolymodScriptClass.scriptInterp.variables.set('$fullClassName#$id', v);
              return true;
            }
          case _:
        }
      }
    }
    return false;
  }

  function assignOp(op, fop:Dynamic->Dynamic->Dynamic)
  {
    var me = this;
    binops.set(op, function(e1, e2) return me.evalAssignOp(op, fop, e1, e2));
  }

  function evalAssignOp(op, fop, e1, e2):Dynamic
  {
    var v:Dynamic = null;

    switch (Tools.expr(e1))
    {
      case EIdent(id):
        @:privateAccess
        {
          if (_proxy != null)
          {
            var decl = _proxy.findVar(id);
            if (decl != null)
            {
              var value = switch (decl.get)
              {
                case "never":
                  error(EInvalidPropGet(id));
                default:
                  expr(e1);
              }

              v = fop(value, expr(e2));

              switch (decl.set)
              {
                case "set":
                  final setName = 'set_$id';
                  if (_propTrack.exists(setName))
                  {
                    switch (decl.get)
                    {
                      case 'get':
                        var field = _proxy.findField(id);
                        var hasIsVar = false;
                        for (m in field?.meta ?? [])
                        {
                          if (m.name == ':isVar')
                          {
                            hasIsVar = true;
                            break;
                          }
                        }
                        if (!hasIsVar) return error(EPropVarNotReal(id));
                      default:
                    }
                  }
                  else
                  {
                    _propTrack.set(setName, true);
                    var r = _proxy.callFunction(setName, [v]);
                    _propTrack.remove(setName);
                    return r;
                  }
                // Fallback
                case "never":
                  error(EInvalidPropSet(id));
                  return v;
              }
            }
          }
        }


        // Fallback to local variable or static field
        var l = locals.get(id);
        v = fop(expr(e1), expr(e2));
        if (l != null && l.isfinal && l.r != null)
        {
          return error(EInvalidFinalSet(id));
        }

        if (l == null)
        {
          var fullClassName:String = getClassFullyQualifiedName();
          if (PolymodScriptClass.hasScriptClassStaticField(fullClassName, id))
          {
            if (assignPrivateStaticSet(fullClassName, id, v)) return v;
            return PolymodScriptClass.setScriptClassStaticField(fullClassName, id, v, inBypassAccessor);
          }
          setVar(id, v);
        }
        else
        {
          if (l.isstatic)
          {
            var fullName = '${getClassFullyQualifiedName()}#${this.currentFunction}#$id';
            PolymodScriptClass.scriptInterp.variables.set(fullName, v);
          }
          l.r = v;
        }
      case EField(e, f):
        var obj = fieldTarget(e);
        v = fop(get(obj, f), expr(e2));
        if (obj is PolymodStaticClassReference)
        {
          var fullClassName = cast(obj, PolymodStaticClassReference).getFullyQualifiedName();

          if (assignPrivateStaticSet(fullClassName, f, v)) return v;
        }

        v = set(obj, f, v);
      case EArray(e, index):
        var arr:Dynamic = expr(e);
        var index:Dynamic = expr(index);
        if (isMap(arr))
        {
          v = fop(getMapValue(arr, index), expr(e2));
          setMapValue(arr, index, v);
        }
        else
        {
          v = fop(arr[index], expr(e2));
          arr[index] = v;
        }
      default:
        return error(EInvalidOp(op));
    }
    return v;
  }

  function increment(e:Expr, prefix:Bool, delta:Int):Dynamic
  {
    #if hscriptPos
    curExpr = e;
    #end

    switch (Tools.expr(e))
    {
      case EIdent(id):
        @:privateAccess
        {
          if (_proxy != null)
          {
            var decl = _proxy.findVar(id);
            if (decl != null)
            {
              var v = switch (decl.get)
              {
                case "never":
                  error(EInvalidPropGet(id));
                default:
                  expr(e);
              }

              if (prefix) v += delta;

              switch (decl.set)
              {
                case "set" if (!inBypassAccessor):
                  final setName = 'set_$id';
                  if (_propTrack.exists(setName))
                  {
                    switch (decl.get)
                    {
                      case 'get':
                        var field = _proxy.findField(id);
                        var hasIsVar = false;
                        for (m in field?.meta ?? [])
                        {
                          if (m.name == ':isVar')
                          {
                            hasIsVar = true;
                            break;
                          }
                        }
                        if (!hasIsVar) return error(EPropVarNotReal(id));
                      default:
                    }
                  }
                  else
                  {
                    _propTrack.set(setName, true);
                    var r = _proxy.callFunction(setName, [prefix ? v : (v + delta)]);
                    _propTrack.remove(setName);
                    return r;
                  }
                case "never":
                  return error(EInvalidPropSet(id));
              }
            }
          }
        }

        var l = locals.get(id);
        var v:Dynamic = (l == null) ? resolve(id) : l.r;

        if (l != null && l.isfinal && l.r != null) return error(EInvalidFinalSet(id));

        if (prefix)
        {
          v += delta;
          if (l == null)
          {
            var fullClassName:String = getClassFullyQualifiedName();
            if (PolymodScriptClass.hasScriptClassStaticField(fullClassName, id))
            {
              if (assignPrivateStaticSet(fullClassName, id, v)) return v;
              return PolymodScriptClass.setScriptClassStaticField(fullClassName, id, v, inBypassAccessor);
            }
            setVar(id, v);
          }
          else
          {
            if (l.isstatic)
            {
              var fullName = '${getClassFullyQualifiedName()}#${this.currentFunction}#$id';
              PolymodScriptClass.scriptInterp.variables.set(fullName, v);
            }
            l.r = v;
          }
        }
        else
        {
          var newVal = v + delta;
          if (l == null)
          {
            var fullClassName:String = getClassFullyQualifiedName();
            if (PolymodScriptClass.hasScriptClassStaticField(fullClassName, id))
            {
              if (assignPrivateStaticSet(fullClassName, id, newVal)) return v;
              return PolymodScriptClass.setScriptClassStaticField(fullClassName, id, newVal, inBypassAccessor);
            }
            setVar(id, newVal);
          }
          else
          {
            if (l.isstatic)
            {
              var fullName = '${getClassFullyQualifiedName()}#${this.currentFunction}#$id';
              PolymodScriptClass.scriptInterp.variables.set(fullName, newVal);
            }
            l.r = newVal;
          }
        }
        return v;
      case EField(e, f):
        var obj = fieldTarget(e);
        var v:Dynamic = get(obj, f);

        if (obj is PolymodStaticClassReference)
        {
          var fullClassName = cast(obj, PolymodStaticClassReference).getFullyQualifiedName();
          var newVal = v;

          if (prefix)
            newVal += delta;
          else
            newVal = v + delta;

          if (assignPrivateStaticSet(fullClassName, f, newVal)) return prefix ? newVal : v;
        }

        if (prefix)
        {
          v += delta;
          set(obj, f, v);
        }
        else
          set(obj, f, v + delta);
        return v;
      case EArray(e, index):
        var arr:Dynamic = expr(e);
        var index:Dynamic = expr(index);
        if (isMap(arr))
        {
          var v = getMapValue(arr, index);
          if (prefix)
          {
            v += delta;
            setMapValue(arr, index, v);
          }
          else
          {
            setMapValue(arr, index, v + delta);
          }
          return v;
        }
        else
        {
          var v = arr[index];
          if (prefix)
          {
            v += delta;
            arr[index] = v;
          }
          else
            arr[index] = v + delta;
          return v;
        }
      default:
        return error(EInvalidOp((delta > 0) ? "++" : "--"));
    }
  }

  public function execute(expr:Expr):Null<Dynamic>
  {
    // If this function is being called (and not executeEx),
    // PolymodScriptClass is not being used to call the expression.
    // This happens during callbacks and in some other niche cases.
    // In this case, we know the parent caller doesn't have error handling!
    // That means we have to do it here.
    try
    {
      return executeEx(expr);
    }
    catch (err:Expr.Error)
    {
      this.currentFunction = null;
      PolymodScriptClass.reportError(err, getClassFullyQualifiedName());
      return null;
    }
    catch (err:Dynamic)
    {
      throw err;
    }
    this.currentFunction = null;
  }

  public function executeEx(expr:Expr):Dynamic
  {
    // Directly call execute (assume error handling happens higher).
    depth = 0;
    locals = [];
    declared = [];
    return exprReturn(expr);
  }

  public function executeFunction(fn:FunctionDecl, fnName:String, args:Array<Dynamic>):Dynamic
  {
    var oldDepth:Int = this.depth;
    var oldLocals = this.locals;
    var oldDeclared = this.declared;
    var oldCurrentFunction = this.currentFunction;

    this.locals = [];
    this.declared = [];
    this.depth++;
    this.currentFunction = fnName;

    setFunctionValues(fn, args, fnName, false);

    var result:Null<Dynamic> = null;
    var exception:Null<Dynamic> = null;
    try
    {
      result = exprReturn(fn.expr);
    }
    catch (err:Dynamic)
    {
      exception = err;
    }

    this.depth = oldDepth;
    this.locals = oldLocals;
    this.declared = oldDeclared;
    this.currentFunction = oldCurrentFunction;

    // Assuming this error will be handled higher.
    if (exception != null)
    {
      throw exception;
    }

    return result;
  }

  function exprReturn(e):Null<Dynamic>
  {
    try
    {
      return expr(e);
    }
    catch (e:Stop)
    {
      switch (e)
      {
        case SBreak:
          throw "Invalid break";
        case SContinue:
          throw "Invalid continue";
        case SReturn:
          var v = returnValue;
          returnValue = null;
          return v;
      }
    }
    return null;
  }

  function duplicate<T>(h:Map<String, T>)
  {
    var h2 = new Map();
    for (k in h.keys()) h2.set(k, h.get(k));
    return h2;
  }

  function restore(old:Int)
  {
    while (declared.length > old)
    {
      var d = declared.pop();
      locals.set(d.n, d.old);
    }
  }

  public function error(e:#if hscriptPos ErrorDef #else Error #end,
    rethrow = false):Null<Dynamic>
  {
    #if hscriptPos var e = new Error(e, curExpr?.pmin ?? 0, curExpr?.pmax ?? 0, curExpr?.origin ?? 'unknown', curExpr?.line ?? 0); #end
    if (rethrow) this.rethrow(e)
    else
      throw e;
    return null;
  }

  inline function rethrow(e:Dynamic)
  {
    #if hl
    hl.Api.rethrow(e);
    #else
    throw e;
    #end
  }

  function resolve(id:String):Null<Dynamic>
  {
    _nextCallObject = null;
    if (id == "super")
    {
      if (_proxy == null)
      {
        error(EInvalidInStaticContext("super"));
      }
      else if (!_proxy._superConstructorCalled)
      {
        if (_proxy._c.extend == null)
          error(EClassInvalidSuper);

        _proxy._superConstructorCalled = true;
        if (Std.isOfType(_proxy.superClass, PolymodScriptClass))
        {
          var superCls:PolymodScriptClass = cast _proxy.superClass; // Explicit cast for cross-platform compatibility.
          return Reflect.makeVarArgs(superCls.callConstructor); // We will be calling the superclass constructor.
        }
        else
        {
          return Reflect.makeVarArgs(_proxy.createSuperClass); // We can't get a native class constructor at runtime right now unfortunately, so we just return the class itself to instantiate it.
        }
      }
      else
      {
        return _proxy.superClass;
      }
    }
    else if (id == "this")
    {
      if (_proxy != null)
      {
        return _proxy;
      }
      else
      {
        error(EInvalidInStaticContext("this"));
      }
    }
    else if (id == "null")
    {
      return null;
    }

    if (variables.exists(id))
    {
      // NOTE: id may exist but be null
      return variables.get(id);
    }

    if (defaultVariables.exists(id))
    {
      return defaultVariables.get(id);
    }

    // OVERRIDE CHANGE: Allow access to modules for calling static functions.

    // Attempt to access an import.
    if (getClassDecl() != null)
    {
      // This scripted class has imports.

      var importedClass:ClassImport = getClassDecl().imports.get(id);
      if (importedClass != null)
      {
        // Check if it's a static field import
        if (importedClass.field)
        {
          var path:Array<String> = importedClass.fullPath.split('.');
          var clsName:String = importedClass.pkg.join('.');
          var fldName:String = path[path.length - 1];
          var ref:Dynamic = importedClass.cls;
          if (ref == null) ref = importedClass.enm;
          if (ref == null) ref = importedClass.abs;
          if (ref == null) ref = PolymodStaticClassReference.tryBuild(clsName);
          if (ref == null) ref = PolymodEnum.tryBuild(clsName);
          if (ref != null)
          {
            return get(ref, fldName);
          }
        }
        else
        {
          if (importedClass.cls != null) return importedClass.cls;
          if (importedClass.enm != null) return importedClass.enm;
          if (importedClass.abs != null) return importedClass.abs;

          var enumResult = PolymodEnum.tryBuild(importedClass.fullPath);
          if (enumResult != null) return enumResult;

          // Resolve imported scripted interface.
          var resultInterface = PolymodStaticInterfaceReference.tryBuild(importedClass.fullPath);
          if (resultInterface != null) return resultInterface;

          // Resolve imported scripted classes.
          var result = PolymodStaticClassReference.tryBuild(importedClass.fullPath);
          if (result != null) return result;

          // If we are here, there is an imported class whose value is null, and it isn't a scripted class.
          // This means that we are attempting to access a BLACKLISTED module.
          error(EBlacklistedModule(importedClass.fullPath));
        }
      }
    }

    // Allow access to scripted classes for calling static functions.

    if (getClassDecl() != null)
    {
      if (getClassDecl().name == id)
      {
        // Self-referencing
        return new PolymodStaticClassReference(getClassDecl());
      }

      freshLookups();
      if (_plainDecl != getClassDecl())
      {
        _plainDecl = getClassDecl();
        _plainIds.clear();
      }

      if (!_plainIds.exists(id))
      {
        // Try to retrieve a scripted reference with this name in the same package.
        if (getClassDecl().pkg != null && getClassDecl().pkg.length > 0)
        {
          var localClassId = getClassDecl().pkg.join('.') + '.' + id;

          var enumResult = PolymodEnum.tryBuild(localClassId);
          if (enumResult != null) return enumResult;

          var resultInterface = PolymodStaticInterfaceReference.tryBuild(localClassId);
          if (resultInterface != null) return resultInterface;

          var result = PolymodStaticClassReference.tryBuild(localClassId);
          if (result != null) return result;
        }

        // Try to retrieve a reference with this name in the base package.
        var result = resolveDottedPath(id);
        if (result != null) return result;

        _plainIds.set(id, true);
      }
    }

    if (_proxy != null)
    {
      // We are calling a LOCAL function from the same module.
      // We first check if any of the child classes has overridden the scripted function
      var topScriptClass = _proxy.getMostTopASC();
      if (topScriptClass != _proxy)
      {
        while (Std.isOfType(topScriptClass, PolymodScriptClass))
        {
          if (topScriptClass.hasScriptFunction(id) ?? false)
          {
            _nextCallObject = topScriptClass;
            return topScriptClass.resolveField(id);
          }
          topScriptClass = topScriptClass.superClass;
        }
      }

      // Try to find the function within the scripted class itself.
      if (_proxy.findFunction(id, true) != null)
      {
        _nextCallObject = _proxy;
        return _proxy.resolveField(id);
      }
      else if (_proxy.superHasField(id))
      {
        _nextCallObject = _proxy.superClass;

        if (Std.isOfType(_proxy.superClass, PolymodScriptClass))
        {
          var superClass:PolymodAbstractScriptClass = cast(_proxy.superClass, PolymodScriptClass);
          superClass.inBypassAccessor = inBypassAccessor;
          return superClass.fieldRead(id);
        }

        // Check dat blacklist
        if (PolymodScriptClass.blacklistedInstanceFieldsOf(Util.getTypeNameOf(_proxy.superClass)).contains(id))
        {
          return error(EBlacklistedField(id));
        }

        if (inBypassAccessor)
          return Reflect.field(_proxy.superClass, id);
        else
          return Reflect.getProperty(_proxy.superClass, id);
      }
      else if (_proxy.hasPurgedScriptFunction(id))
      {
        error(EPurgedFunction(id));
      }
      else
      {
        try
        {
          var r = _proxy.resolveField(id, inBypassAccessor);
          _nextCallObject = _proxy;
          return r;
        }
        catch (e:Dynamic)
        {
          // Skip and fall through to the next case.
        }
      }
    }

    if (getClassDecl() != null)
    {
      freshLookups();
      if (_enumIdents.exists(id)) return _enumIdents.get(id);

      // Try to resolve enum constructors from imported enums.
      for (imp in getClassDecl().imports)
      {
        if (imp.enm != null)
        {
          var enm = imp.enm;
          var names:Null<Array<String>> = _enumNames.get(imp.fullPath);
          if (names == null)
          {
            names = Type.getEnumConstructs(enm);
            _enumNames.set(imp.fullPath, names);
          }
          if (names.contains(id))
          {
            var found:Dynamic = get(enm, id);
            _enumIdents.set(id, found);
            return found;
          }
        }
        else if (_scriptEnumDescriptors.exists(imp.fullPath))
        {
          checkTypeForDeprecation(imp.fullPath);

          var enm = PolymodEnum.tryBuild(imp.fullPath);

          if (enm.hasField(id))
          {
            return enm.getField(id);
          }
        }
      }

      // Local script enums check.
      for (name => enm in _scriptEnumDescriptors)
      {
        if (enm.pkg != getClassDecl().pkg) continue;
        checkTypeForDeprecation(name);

        var enm = PolymodEnum.tryBuild(name);

        if (enm.hasField(id))
        {
          return enm.getField(id);
        }
      }

      // We are retrieving an adjacent field from a static context.
      return PolymodScriptClass.getScriptClassStaticField(getClassFullyQualifiedName(), id, inBypassAccessor);
    }

    // If we're here, the field definitely doesn't exist.
    error(EUnknownVariable(id));

    return null;
  }


  /**
   * Tries to resolve the type of an imported class, which will end up in `cls`, `enm` or `abs`.
   * @param importedClass The import to resolve.
   * @param ignoreEnums Whether to skip resolving enums. Used when resolving a `using` import.
   * @param isFieldImport Whether this import points to a static field rather than a module itself.
   * @return `false` if this import was blacklisted, otherwise always `true`.
   */
  static function resolveImportedClass(importedClass:ClassImport, ignoreEnums:Bool = false, isFieldImport:Bool = false):Bool
  {
    // The path without the possibly included module name, which resolve methods disregard.
    final modulelessPath:String = importedClass.pkg.slice(0, -1).concat([importedClass.name]).join('.');
    var paths:Array<String> = [importedClass.fullPath, modulelessPath];
    // If this is a static field import, we only search for the host class
    paths = isFieldImport ? [importedClass.pkg.join('.')] : paths;
    for (fullPath in paths)
    {
      if (PolymodScriptClass.importOverrides.exists(fullPath))
      {
        if (PolymodScriptClass.backwardsCompatibilityImports.exists(fullPath))
        {
          // This import alias is a backwards compatibility import, notify the user that they should change the class to the provided one.
          backwardsCompatibilityImport(fullPath);
        }

        // importOverrides can exist but be null (if it was set to null).
        // If so, that means the class is blacklisted.
        importedClass.cls = PolymodScriptClass.importOverrides.get(fullPath) ?? return false;
        break;
      }
      else if (PolymodScriptClass.abstractClassImpls.exists(fullPath))
      {
        // We used a macro to map each abstract to its implementation.
        importedClass.abs = PolymodScriptClass.abstractClassImpls.get(fullPath);
        break;
      }
      else if (PolymodScriptClass.classTypedefs.exists(fullPath))
      {
        importedClass.cls = PolymodScriptClass.classTypedefs.get(fullPath);
        break;
      }
      else if (PolymodScriptClass.enumTypedefs.exists(fullPath))
      {
        importedClass.enm = PolymodScriptClass.enumTypedefs.get(fullPath);
      }
      else if (!PolymodScriptClass.interfaceImpls.exists(fullPath)) // Base interfaces can be resolved, we don't want that.
      {
        var resultCls:Class<Dynamic> = Type.resolveClass(fullPath);
        #if POLYMOD_CPPIA
        if (resultCls != null && PolymodCppiaClassReference.isInactiveCppiaClass(fullPath)) resultCls = null;
        #end
        if (resultCls != null)
        {
          #if POLYMOD_WHITE_LIST
          var resultClsPath = Type.getClassName(resultCls);
          if (#if POLYMOD_CPPIA !PolymodCppiaClassReference.hasCppiaClass(resultClsPath) && #end !PolymodScriptClass.importWhitelist.contains(resultClsPath))
          {
            return false; // the class isn't in the whitlist and isn't cppia class.
          }
          #end

          importedClass.cls = resultCls;
          break;
        }

        if (ignoreEnums) continue;
        // If the class is not found, try to find it as an enum.
        var resultEnm:Enum<Dynamic> = Type.resolveEnum(fullPath);
        if (resultEnm != null)
        {
          importedClass.enm = resultEnm;
          break;
        }
      }
    }

    return true;
  }

  static function resolveImportedScriptClass(imp:ClassImport):Bool
  {
    if (PolymodScriptClass.interfaceImpls.exists(imp.fullPath)
      || _scriptInterfaceDescriptors.exists(imp.fullPath)
      || _scriptClassDescriptors.exists(imp.fullPath)
      || _scriptEnumDescriptors.exists(imp.fullPath))
    {
      return true;
    }
    return false;
  }

  /**
   * Resolves an expression based on its type.
   *
   * @param e The expression to resolve.
   * @return The result of that expression.
   *   For example, a function call returns its return value, and a constructor call returns the constructed object.
   */
  @:noDebug // Greatly reduce the size of stack frames at the expense of worse debugging for this function.
  public function expr(e:Expr):Null<Dynamic>
  {
    #if hscriptPos
    curExpr = e;
    #end
    switch (Tools.expr(e))
    {
      case EConst(c):
        // A constant, such as a number or hardcoded string.
        return expr_EConst(c);

      case EIdent(id):
        // Resolves an identifier, like a variable name.
        return expr_EIdent(id);

      case EVar(_) | EFinal(_):
        // A variable declaration, final or var.
        return expr_EVar(e);

      case EParent(ei):
        return expr(ei);

      case EBlock(exprs):
        // Resolve an expression block.
        return expr_EBlock(exprs);

      case EField(e, f):
        // Resolve a member field access.
        return expr_EField(e, f);

      case EBinop(op, e1, e2):
        // Resolve a binary operation (two arguments, like x + y).
        return expr_EBinop(op, e1, e2);

      case EUnop(op, prefix, e):
        // Resolve a unary operation (one argument, like !x).
        return expr_EUnop(op, prefix, e);

      case ECall(e, params):
        // Resolve a call to a given function, with a given set of parameters.
        return expr_ECall(e, params);

      case EIf(econd, e1, e2):
        // Resolve an if/else block.
        // Use `isTrue()` for conditions so every target agrees on which values count as true.
        if (isTrue(expr(econd))) return expr(e1);

        return (e2 != null) ? expr(e2) : null;

      case EWhile(econd, e):
        // Resolve a while loop.
        whileLoop(econd, expr.bind(e));
        return null;

      case EFor(v, it, e):
        // Resolve a for loop.
        forLoop(v, it, expr.bind(e));
        return null;

      case EBreak:
        // `break;` in a loop.
        throw Stop.SBreak;

      case EContinue:
        // `continue;` in a loop.
        throw Stop.SContinue;

      case ECast(ei, _type):
        // Cast an expression.
        return expr(ei);

      case EFunction(params, fexpr, name, ret):
        // Resolve a function definition.
        return expr_EFunction(params, fexpr, name, ret);

      case EReturn(e):
        // Resolve a return expression.
        returnValue = e == null ? null : expr(e);
        throw Stop.SReturn;

      case EArray(e, index):
        // Resolve an array access.
        return expr_EArray(e, index);

      case EArrayDecl(exprs):
        // Resolve an array access.
        return expr_EArrayDecl(exprs);

      case EComprehension(e, index):
        // Resolve an array comprehension.
        return expr_EComprehension(e, index);

      case ENew(cl, params):
        // Construct a new class member with the given constructor arguments.
        return expr_ENew(cl, params);

      case EThrow(e):
        // If there is a try/catch block, the error will be caught.
        // If there is no try/catch block, the error will be reported.
        error(EScriptThrow(expr(e)));

      case ETry(e, catches):
        // Resolve a try/catch block.
        return expr_ETry(e, catches);

      case EObject(fl):
        // Construct an anonymous object with the given fields.
        return expr_EObject(fl);

      case ETernary(econd, e1, e2):
        // Resolve a ternary expression.
        return isTrue(expr(econd)) ? expr(e1) : expr(e2);

      case ESwitch(e, cases, defaultCase):
        // Resolve a switch/case expression.
        return expr_ESwitch(e, cases, defaultCase);

      case EDoWhile(econd, e):
        // Resolve a do/while loop.
        doWhileLoop(econd, expr.bind(e));
        return null;

      case EMeta(name, args, e):
        // Resolve @:metadata attached to an expression.
        return expr_EMeta(name, args, e);

      case ECheckType(ei, _type):
        return expr(ei);

      case EForGen(it, e):
        return expr_EForGen(it, e);
      case EEReg(r, opt):
        return expr_EEReg(r, opt);

    }
    return null;
  }

  @:noInline function expr_EEReg(r:String, opt:String):EReg
  {
    return new EReg(r, opt);
  }

  @:noInline function expr_EForGen(it:Expr, e:Expr):Null<Dynamic>
  {
    Tools.getKeyIterator(it, (vk, vv, it) ->
    {
      if (vk == null)
      {
        #if hscriptPos
        curExpr = it;
        #end
        error(ECustom('Invalid for expression'));
        return;
      }
      forKeyValueLoop(vk, vv, it, expr.bind(e));
    });
    return null;
  }

  @:noInline function expr_ENew(cl:String, params:Array<Expr>):Null<Dynamic>
  {
    var a = new Array();
    for (e in params) a.push(expr(e));
    return cnew(cl, a);
  }

  @:noInline function expr_EObject(fl:Array<{name:String, e:Expr}>):Null<Dynamic>
  {
    var o = {};
    for (f in fl) set(o, f.name, expr(f.e));
    return o;
  }

  @:noInline function expr_EArray(e:Expr, index:Expr):Null<Dynamic>
  {
    // NOTE: This is for array ACCESS, not array declaration.

    var arr:Dynamic = expr(e);
    var index:Dynamic = expr(index);

    if (arr == null)
    {
      if (nullSafeAccess) return null;
      error(ENullObjectReference('array[$index]'));
    }
    if (isMap(arr)) return getMapValue(arr, index);

    return arr[index];
  }

  @:noInline function expr_EFunction(params:Array<Argument>, fexpr:Expr, ?name:String, ?ret:CType):Null<Dynamic>
  {
    var capturedLocals = duplicate(this.locals);
    var capturedCallObject = this._nextCallObject;
    var capturedClassDeclOverride = this._classDeclOverride;
    var capturedFunctionName = this.currentFunction;
    var me = this;

    // Set to true if this throws an uncaught exception.
    var purged:Bool = false;

    // This CREATES a new function in memory, that we call later.
    var newFun:Dynamic = Reflect.makeVarArgs(function (args:Array<Dynamic>):Dynamic
    {
      // Skip if this function threw an uncaught error previously.
      if (purged) return null;

      if (args == null) args = [];

      try
      {
        validateArgumentCount(params, args, name);

        // make sure mandatory args are forced
        var args2 = [];
        var pos = 0;
        for (p in params)
        {
          if (pos < args.length)
          {
            var arg = args[pos++];
            if (arg == null && p.value != null)
            {
              args2.push(expr(p.value));
            }
            else
            {
              args2.push(arg);
            }
          }
          else
          {
            if (p.value != null)
            {
              args2.push(expr(p.value));
            }
            else
            {
              args2.push(null);
            }
          }
        }
        args = args2;
      }
      catch (err:Dynamic)
      {
        // Exception while parsing arguments.

        // Check if the error might get caught later.
        if (me.currentFunction != null) throw err;
        if (inTry) throw err;

        // An uncaught error was thrown, purge the function.
        purged = true;

        var callerClsDecl = me._classDeclOverride;
        me._classDeclOverride = capturedClassDeclOverride;

        if (err is Expr.Error)
        {
          PolymodScriptClass.reportError(err, getClassFullyQualifiedName(), '${name ?? capturedFunctionName}.anonymous');
          return null;
        }

        Polymod.error(
          SCRIPT_RUNTIME_EXCEPTION,
          'An uncaught exception was thrown while calling anonymous function "${getClassFullyQualifiedName()}.${name ?? capturedFunctionName}.anonymous()":\n$err\n${Util.fetchCallStack()}',
          SCRIPT_RUNTIME
        );

        me._classDeclOverride = callerClsDecl;
        return null;
      }

      var old = me.locals;
      var oldDepth = me.depth;
      var oldCallObject = me._nextCallObject;
      var oldClsDeclOverride = me._classDeclOverride;
      var oldFunctionName = me.currentFunction;
      me.depth++;
      me.locals = duplicate(capturedLocals);
      me._nextCallObject = capturedCallObject;
      me._classDeclOverride = capturedClassDeclOverride;
      me.currentFunction = capturedFunctionName;

      name ??= capturedFunctionName;

      for (i in 0...params.length)
      {
        me.locals.set(params[i].name, {
          r: args[i]
        });
      }
      var oldDecl = declared.length;
      var r = null;

      inline function restoreContext()
      {
        restore(oldDecl);
        me.locals = old;
        me.depth = oldDepth;
        me._nextCallObject = oldCallObject;
        me._classDeclOverride = oldClsDeclOverride;
        me.currentFunction = oldFunctionName;
      }

      if (inTry)
      {
        // True if the SCRIPT wraps the function in a try/catch block.
        try
        {
          r = me.exprReturn(fexpr);
        }
        catch (e:Dynamic)
        {
          restoreContext();
          #if neko
          neko.Lib.rethrow(e);
          #else
          throw e;
          #end
        }
      }
      else
      {
        // There is no try/catch block. We can add some custom error handling.
        try
        {
          r = me.exprReturn(fexpr);
        }
        catch (err:Expr.Error)
        {
          var eFuncName = '$name.anonymous';
          PolymodScriptClass.reportError(err, getClassFullyQualifiedName(), eFuncName);

          // Purge this function...
          purged = true;
          // ...and the function that created it (ignore nested functions).
          if (_proxy != null && capturedFunctionName != null) _proxy.purgeFunction(capturedFunctionName);

          r = null;
        }
        catch (err:Dynamic)
        {

          if (oldFunctionName != null)
          {
            // Function was called by another script
            restoreContext();
            throw err;
          }
          else
          {
            // Function was called by the game.
            Polymod.error(
              SCRIPT_RUNTIME_EXCEPTION,
              'An uncaught exception was thrown while calling anonymous function "${getClassFullyQualifiedName()}.$name.anonymous()":\n$err\n${Util.fetchCallStack()}',
              SCRIPT_RUNTIME
            );

            r = null;
          }
        }
      }

      restoreContext();
      return r;
    });

    if (name != null)
    {
      // function-in-function is a local function
      declared.push({
        n: name,
        old: locals.get(name)
      });
      var ref = {
        r: newFun
      };
      locals.set(name, ref);
      capturedLocals.set(name, ref); // allow self-recursion
    }
    return newFun;
  }

  @:noInline function expr_ETry(e:Expr, catches:Array<{name:String, t:Null<CType>, e:Expr}>):Null<Dynamic>
  {
    var old = declared.length;
    var oldTry = inTry;
    var catchList = catches.copy();
    try
    {
      inTry = true;
      var v:Dynamic = expr(e);
      restore(old);
      inTry = oldTry;
      return v;
    }
    catch (e:Stop)
    {
      // Continue to throw the original error.
      inTry = oldTry;
      throw e;
    }
    catch (error:Dynamic)
    {
      // This function'll call recurively so that multiple catch functions can still be called.
      return handleCatch(error, catchList, old, oldTry);
    }
  }

  @:noInline function expr_EConst(c:Const):Null<Dynamic>
  {
    switch (c)
    {
      case CInt(v):
        return v;

      case CFloat(f):
        return f;

      case CString(s):
        return s;
    }
  }

  @:noInline function expr_EIdent(id:String):Null<Dynamic>
  {
    if (id == '_' && inSwitchBinop)
    {
      // We're currently in a binop switch expression.
      // There's a chance a right-side function might try using this while evaluating expressions.
      return curSwitchBinopValue;
    }

    // When resolving a variable, check if it is a property with a getter, and call it if necessary.
    @:privateAccess
    {
      if (_proxy != null)
      {
        var decl = _proxy.findVar(id);
        if (decl != null)
        {
          var hasIsVar:Bool = _proxy.findField(id)?.meta.findIndex((m) -> m.name == ':isVar') != -1;
          switch (decl.get)
          {
            case 'get' if (!inBypassAccessor):
              final getName = 'get_$id';
              if (_propTrack.exists(getName))
              {
                switch (decl.set)
                {
                  case 'set', 'never':
                    if (!hasIsVar) return error(EPropVarNotReal(id));

                  default:
                }
              }
              else
              {
                _propTrack.set(getName, true);
                var result = _proxy.callFunction(getName);
                _propTrack.remove(getName);
                return result;
              }

            case 'never':
              if (!hasIsVar) return error(EPropVarNotReal(id));

            case 'null':

          }
        }
      }
    }

    var l = locals.get(id);
    if (l != null) return l.r;

    return resolve(id);
  }

  @:noInline function expr_EVar(e:Expr):Null<Dynamic>
  {
    switch (Tools.expr(e))
    {
      case EVar(name, type, expression, isStatic):
        return declareVariable(name, type, expression, isStatic, false);
      case EFinal(name, type, expression, isStatic):
        return declareVariable(name, type, expression, isStatic, true);
      default:
        throw 'Expected EVar or EFinal, got ${Tools.expr(e)}';
    }
  }

  function declareVariable(name:String, type:Null<CType>, expression:Null<Expr>, isStatic:Bool, isFinal:Bool):Null<Dynamic>
  {
    validateAssignment(expression);

    if (isStatic)
    {
      var varName = '${this.currentFunction}_$name';
      var clsName = getClassFullyQualifiedName();
      var result:Dynamic = null;
      if (clsName != null && this.currentFunction != null)
      {
        if ((locals.exists(name) && locals.get(name).isstatic) || PolymodScriptClass.hasScriptClassStaticField(clsName, varName))
        {
          error(ECustom('The expanded name of static local "$varName" conflicts with another static field'));
          return null;
        }

        // Special name for static locals so they get stored in the class static variables
        var fullName = '$clsName#${this.currentFunction}#$name';
        if (PolymodScriptClass.scriptInterp.variables.exists(fullName))
        {
          result = PolymodScriptClass.scriptInterp.variables.get(fullName);
        }
        else
        {
          var id:String = switch (Tools.expr(expression))
          {
            case ESwitch(_):
              error(EInvalidStaticLocalInit(varName, 'cannot use a switch expression as an initializer'));
              null;
            case EIdent(i):
              i;
            case EField(e, _):
              getIdent(e);
            default:
              null;
          }

          if (id != null)
          {
            if (locals.exists(id) && !(locals.get(id).isstatic ?? false))
            {
              error(EInvalidStaticLocalInit(varName, 'cannot use local variable "$id" as an initializer'));
            }
            else if (_proxy != null)
            {
              if (id == 'this' || id == 'super')
              {
                error(EInvalidStaticLocalInit(varName, 'cannot use "this" as initialization'));
              }
              else if (_proxy.findField(id) != null)
              {
                error(EInvalidStaticLocalInit(varName, 'cannot use instance field "$id" as an initializer'));
              }
            }
          }

          result = expression != null ? exprWithType(expression, type) : null;
          PolymodScriptClass.scriptInterp.variables.set(fullName, result);
        }

        declared.push({
          n: name,
          old: locals.get(name)
        });

        locals.set(name, {
          r: result,
          isfinal: isFinal,
          isstatic: true
        });

        return null;
      }
    }

    declared.push({
      n: name,
      old: locals.get(name)
    });

    var result:Dynamic = (expression != null) ? exprWithType(expression, type) : null;

    locals.set(name, {
      r: result,
      isfinal: isFinal,
      isstatic: false
    });

    return null;
  }

  @:noInline function expr_ESwitch(e:Expr, cases:Array<{values:Array<Expr>, guard:Expr, expr:Expr}>, ?defaultExpr:Expr):Null<Dynamic>
  {
    var val:Dynamic = expr(e);

    var old:Int = declared.length;
    var match = false;
    for (c in cases)
    {
      inSwitchCase = true;
      for (v in c.values)
      {
        if (evalSwitchCase(val, v, e))
        {
          match = true;
          break;
        }
      }

      // Clear these as we shouldn't need this anymore.
      // `_` is never supposed to be a local wildcard variable in expressions.
      curSwitchBinopValue = null;
      locals.remove('_');

      // Continue to the next case if the guard for this one isn't met.
      // We evaluate later to make sure any wildcard variables don't error.
      if (c.guard != null && expr(c.guard) == false) continue;

      inSwitchCase = false;
      if (match)
      {
        try
        {
          val = expr(c.expr);
        }
        catch (e:Stop)
        {
          restore(old);
          throw e;
        }
        restore(old);
        break;
      }
    }

    try
    {
      if (!match) val = defaultExpr == null ? null : expr(defaultExpr);
    }
    catch (e:Stop)
    {
      // See above, always rethrow so `return`/`break`/`continue` propagate out of the switch.
      restore(old);
      throw e;
    }
    restore(old);
    return val;
  }

  @:noInline function expr_ECall(e:Expr, params:Array<Expr>):Null<Dynamic>
  {
    switch (Tools.expr(e))
    {
      case EField(e, f):
        var name = getIdent(e);
        var fullPath:Null<String> = null;
        var abs:Null<PolymodStaticAbstractReference> = null;
        if (name != null)
        {
          var imp = getClassDecl()?.imports.get(name);
          if (imp != null)
          {
            fullPath = imp.fullPath;
            abs = imp.abs;
          }
        }
        else if (!startsAtValue(e))
        {
          fullPath = dottedPath(e);
          if (fullPath != null)
          {
            freshLookups();
            if (!_missedPaths.exists(fullPath))
            {
              var resolvedPath = resolveDottedPath(fullPath);
              if (resolvedPath is PolymodStaticAbstractReference)
              {
                abs = resolvedPath;
              }
              else if (resolvedPath == null)
              {
                _missedPaths.set(fullPath, true);
              }
            }
          }
        }

        if (abs != null && abs.hasInlineFunction(f))
        {
          var args:Array<Dynamic> = [];
          for (p in params) args.push(expr(p));

          return abs.callInlineFunction(this, params[0], f, args);
        }
      default:
    }

    var args:Array<Dynamic> = [];
    for (p in params)
    {
      // We push a special `_` string so it's easily identifiable when using `bind`
      // We will later evaluate this when the function itself is called.
      switch (Tools.expr(p))
      {
        case EIdent('_'):
          switch (Tools.expr(e))
          {
            case EField(_, 'bind'):
              args.push('_');
              continue;
            default:
          }
        default:
      }
      args.push(expr(p));
    }

    switch (Tools.expr(e))
    {
      case EField(e, f):
        var obj = fieldTarget(e);
        if (obj == null)
        {
          if (nullSafeAccess) return null;
          error(ENullObjectReference(f));
        }
        return fcall(obj, f, args);
      default:
        return call(null, expr(e), args);
    }
  }

  @:noInline function expr_EBlock(exprs:Array<Expr>):Null<Dynamic>
  {
    var old = declared.length;
    var v = null;
    for (e in exprs) v = expr(e);
    restore(old);
    return v;
  }

  @:noInline function expr_EField(e:Expr, f:String):Null<Dynamic>
  {
    try
    {
      return get(fieldTarget(e), f);
    }
    catch (err:Error)
    {
      var ref = resolveDottedPath('${dottedPath(e)}.$f');
      if (ref == null) throw err;
      return ref;
    }
  }

  @:noInline function expr_EBinop(op:String, e1:Expr, e2:Expr):Null<Dynamic>
  {
    var fop = binops.get(op);
    if (fop == null) error(EInvalidOp(op));
    return fop(e1, e2);
  }

  @:noInline function expr_EUnop(op:String, prefix:Bool, e:Expr):Null<Dynamic>
  {
    var fop = unops.get(op);
    if (fop == null) error(EInvalidOp(op));
    return fop(e, prefix);
  }

  @:noInline function expr_EMeta(name:String, args:Array<Expr>, e:Expr):Null<Dynamic>
  {
    switch (name)
    {
      case ':privateAccess':
        // Check to make sure we aren't already in a private access block.
        // Otherwise the state'll be overwritten and the original block won't work anymore.
        if (!inPrivateAccess)
        {
          inPrivateAccess = true;
          var obj = expr(e); // We evaulate the expression knowing we're in a private access.
          inPrivateAccess = false;
          return obj;
        }
        return expr(e);

      case ':noPrivateAccess':
        // Side note: I really do not see the point of this metadata field, I guess maybe for if you're inside a private access block, but still.
        if (!inNoPrivateAccess)
        {
          inNoPrivateAccess = true;
          var obj = expr(e);
          inNoPrivateAccess = false;
          return obj;
        }
        return expr(e);
      case ':bypassAccessor':
        if (!inBypassAccessor)
        {
          inBypassAccessor = true;
          var obj = expr(e);
          inBypassAccessor = false;
          return obj;
        }
        return expr(e);

      default:
        return expr(e);
    }
  }

  /**
   * Parse an expression, but optionally utilizing additional provided type information.
   * @param e The expression to parse.
   * @param t The explicit type of the expression, if provided.
   * @return The parsed expression.
   */
  public function exprWithType(e:Expr, ?t:CType):Dynamic
  {
    if (t == null)
    {
      return this.expr(e);
    }

    #if hscriptPos
    curExpr = e;
    #end

    switch (Tools.expr(e))
    {
      case EArrayDecl(arr):
        // Initialize an array (or map) from a declaration.
        return expr_EArrayDecl(arr, t);
      case EComprehension(body, isMap):
        // Initialize an array (or map) from a comprehension.
        return expr_EComprehension(body, isMap, t);
      default:
        // Whatever.
    }

    // Fallthrough.
    return this.expr(e);
  }

  function expr_EMap(entries:Array<Expr>, ?typeHint:CType):Dynamic
  {
    var keys = [];
    var values = [];
    for (e in entries)
    {
      switch (Tools.expr(e))
      {
        case EBinop('=>', eKey, eValue):
          // Look for map entries.
          keys.push(expr(eKey));
          values.push(expr(eValue));
        default:
          // Complain about anything else.
          // This error message has been modified to provide more information.
          #if hscriptPos
          curExpr = e;
          #end
          var err = 'Invalid expression in map initialization (expected key=>value, got ${Printer.toString(e)})';
          error(ECustom(err));
      }
    }

    return makeMap(keys, values, typeHint);
  }

  function makeMapEmpty(keyType:CType):Dynamic
  {
    switch (Tools.follow(keyType))
    {
      case CTPath(path, params):
        if (path.length > 0)
        {
          var last = path[path.length - 1];
          switch (last)
          {
            case 'Int':
              return new Map<Int, Dynamic>();
            case 'String':
              return new Map<String, Dynamic>();
            default:
              var fullPath:String = path.join('.');
              var obj:Any = resolveDottedPath(fullPath);
              if (obj == null && getClassDecl()?.imports.exists(fullPath))
              {
                var imp:ClassImport = getClassDecl().imports.get(fullPath);
                if (imp.cls == null && imp.enm == null && imp.abs == null)
                {
                  error(EBlacklistedModule(fullPath));
                }
                obj = imp.enm;
              }
              if (obj is Enum)
              {
                return new haxe.ds.EnumValueMap<Dynamic, Dynamic>();
              }
              else
              {
                return new Map<{}, Dynamic>();
              }
          }
        }

      case CTAnon(_):
        return new Map<{}, Dynamic>();

      default:
        // Whatever.
        error(ECustom('Invalid key type for empty map initialization (${Printer.printType(keyType)}).'));
    }
    return makeMap([], [], keyType);
  }

  @:noInline function expr_EArrayDecl(entries:Array<Expr>, ?typeHint:CType):Dynamic
  {
    var hasElements:Bool = entries.length > 0;
    var hasMapElements:Bool = hasElements && Tools.expr(entries[0]).match(EBinop('=>', _, _));

    if (typeHint != null)
    {
      switch (Tools.follow(typeHint))
      {
        case CTPath(path, params):
          if (path.length > 0)
          {
            var last:String = path[path.length - 1];
            if (last == 'Map')
            {
              if (!hasElements)
              {
                // Properly handle maps with no keys.
                return makeMapEmpty(params[0]);
              }
              else if (hasMapElements)
              {
                return expr_EMap(entries, params[0]);
              }
              else
              {
                var err:String = 'Invalid expression in map initialization (expected key=>value, got ${Printer.toString(entries[0])})';
                error(ECustom(err));
              }
            }
            else if (last == 'Array')
            {
              if (hasMapElements)
              {
                var err:String = 'Invalid expression in array initialization (expected no key=>value pairs, got ${Printer.toString(entries[0])})';
                error(ECustom(err));

              }
              else
              {
                // Simply create an array of elements without special typing.
                return [for (entry in entries) expr(entry)];
              }
            }
          }

        default:
      }
    }

    if (hasMapElements) return expr_EMap(entries);

    return [for (entry in entries) expr(entry)];
  }

  @:noInline function expr_EComprehension(body:Expr, isMap:Bool, ?typeHint:CType):Dynamic
  {
    var entries:Array<Dynamic> = [];
    var keys:Array<Dynamic> = [];
    var values:Array<Dynamic> = [];

    function visitExpr(e:Expr)
    {
      switch (Tools.expr(e))
      {
        case EFor(v, it, e):
          forLoop(v, it, visitExpr.bind(e));

        case EWhile(cond, e):
          whileLoop(cond, visitExpr.bind(e));

        case EDoWhile(cond, e):
          doWhileLoop(cond, visitExpr.bind(e));

        case EForGen(it, e):
          Tools.getKeyIterator(it, (vk, vv, it) ->
          {
            if (vk == null)
            {
              #if hscriptPos
              curExpr = it;
              #end
              error(ECustom('Invalid for expression'));
              return;
            }
            forKeyValueLoop(vk, vv, it, visitExpr.bind(e));
          });

        case EParent(e):
          visitExpr(e);

        case EBlock([e]):
          visitExpr(e);

        case EMeta(_, _, e):
          visitExpr(e);

        case EIf(cond, e1, e2):
          visitExpr(isTrue(expr(cond)) ? e1 : (e2 ?? return));

        case EBinop('=>', e1, e2):
          if (!isMap)
          {
            error(ECustom('Invalid mixed comprehension (got key=>value pair in non-map comprehension)'));
          }
          keys.push(expr(e1));
          values.push(expr(e2));

        default:
          if (isMap)
          {
            error(ECustom('Invalid mixed comprehension (got non key=>value pair in map comprehension)'));
          }
          entries.push(expr(e));
      }
    }

    visitExpr(body);
    if (isMap)
    {
      return makeMap(keys, values, typeHint);
    }
    else
    {
      return entries;
    }
  }

  function evalSwitchCase(val:Dynamic, v:Expr, ?valExpr:Expr):Bool
  {
    var isScriptEnumValue:Bool = val is PolymodEnum.PolymodEnumValue;
    var isEnumValue:Bool = Reflect.isEnumValue(val) || isScriptEnumValue;

    inSwitchBinop = false;
    switch (Tools.expr(v))
    {
      case EParent(e):
        if (evalSwitchCase(val, e, valExpr)) return true;

      case EVar(n), EFinal(n, _, _):
        var isFinal = switch (Tools.expr(v))
        {
          case EFinal(_): true;
          default: false;
        };
        declared.push({
          n: n,
          old: locals.get(n),
        });
        locals.set(n, {
          r: val,
          isfinal: isFinal
        });

        return true;
      case EIdent(ident) if (ident != 'null' && ident != 'true' && ident != 'false'):
        if (isEnumValue)
        {
          if (ident == '_') return true;
          // Resolve the enum value throws an error if it doesn't exist
          var enumValue = resolve(ident);

          return (isScriptEnumValue && PolymodEnum.enumEq(val, enumValue)) || (Reflect.isEnumValue(enumValue) && Type.enumEq(val, enumValue));
        }

        var c:Int = ident.fastCodeAt(0);
        if (c >= 'A'.code && c <= 'Z'.code)
        {
          // Wildcard expressions need to start lowercase.
          error(ECustom('Pattern variable "$ident" must be lower-case or with `var` prefix'));
          return false;
        }

        function checkArrayDecl(e:Expr)
        {
          switch (Tools.expr(e))
          {
            case EParent(e):
              return checkArrayDecl(e);
            case EArrayDecl(_):
              return ident == '_';
            default:
              return true;
          }
        }

        // We'll be setting a local variable that's the same as the switch value.
        // This is a wildcard, so it's automatically a match.
        // Enum array constructor don't throw an error for this, so we check to see if we're in an enum.
        if (valExpr != null && !checkArrayDecl(valExpr))
        {
          error(ECustom('Cannot bind matched tuple to variable "$ident", use "_" instead'));
          return false;
        }

        if (ident != '_')
        {
          declared.push({
            n: ident,
            old: locals.get(ident)
          });
        }
        locals.set(ident, {r: val});

        return true;

      case EField(e, f) if (isScriptEnumValue):
        var enumValue:Dynamic = expr(v);

        // Special case checking for scripted enums as native enums should work fine.
        if (PolymodEnum.enumEq(val, enumValue)) return true;

      case EArrayDecl(_), EObject(_):
        // There's a chance we have an array inside this array so we do this to allow for recursion.
        var matchVal = evalSwitchObject(v, val);
        if (matchVal.match)
        {
          // Make sure to add all of the possible wildcards into the local scope temporarily.
          for (k => local in matchVal.locals)
          {
            if (k != '_')
            {
              declared.push({
                n: k,
                old: locals.get(k),
              });
            }
            locals.set(k, local);
          }
          return true;
        }
      case ECall(e, params) if (isEnumValue):
        var constName:String = switch (Tools.expr(e))
        {
          case EField(_, f): f;
          case EIdent(id): id;
          default: null;
        }

        var valConstructor:String = isScriptEnumValue ? val.value : Type.enumConstructor(val);
        if (valConstructor == constName)
        {
          var enumParams:Array<Dynamic> = null;
          if (isScriptEnumValue)
            enumParams = cast(val, PolymodEnum.PolymodEnumValue).args.copy();
          else
            enumParams = Type.enumParameters(val);

          // We call a method to double-check that this is an enum, this should return the same value if so.
          var enumValue:Dynamic = Reflect.callMethod(val, expr(e), enumParams);
          if ((Reflect.isEnumValue(enumValue) && val == enumValue) || (enumValue is PolymodEnum.PolymodEnumValue && PolymodEnum.enumEq(val, enumValue)))
          {
            var enumLocals:Map<String, LocalVar> = null;

            // Iterate through each parameter and check to make sure the values are the same.
            for (i in 0...params.length)
            {
              var localVarName:Null<String> = null;
              var isFinalVar:Bool = false;
              var paramExpr:Expr = params[i];
              var excludedNames:Array<String> = ['null', 'true', 'false', '_'];

              switch (Tools.expr(paramExpr))
              {
                case EIdent(v) if (!excludedNames.contains(v)):
                  localVarName = v;
                case EVar(v, _, _):
                  localVarName = v;
                case EFinal(v, _, _):
                  localVarName = v;
                  isFinalVar = true;

                case EBinop('=', e1, e2):
                  switch (Tools.expr(e1))
                  {
                    case EIdent(v) if (!excludedNames.contains(v)):
                      localVarName = v;
                    case EVar(v, _, _):
                      localVarName = v;
                    case EFinal(v, _, _):
                      isFinalVar = true;
                      localVarName = v;
                    default:
                  }
                  if (localVarName != null)
                  {
                    if (enumLocals != null && enumLocals.exists(localVarName))
                    {
                      error(EMultipleBoundVariable(localVarName));
                      return false;
                    }
                  }
                  paramExpr = e2;
                default:
              }

              var valParam:Dynamic = enumParams[i];
              if (!evalSwitchCase(valParam, paramExpr))
              {
                // Clear since we don't need it anymore.
                enumLocals?.clear();
                enumLocals = null;
                localVarName = null;

                return false;
              }

              if (localVarName != null)
              {
                enumLocals ??= new Map<String, LocalVar>();
                enumLocals.set(localVarName, {
                  r: valParam,
                  isfinal: isFinalVar
                });
              }
            }

            // If we paramterized any matches, we set them into the local scope now that we know the enum is a match.
            if (enumLocals != null)
            {
              for (k => v in enumLocals)
              {
                declared.push({
                  n: k,
                  old: locals.get(k),
                });
                locals.set(k, v);
              }
            }
            return true;
          }
          return false;
        }
      case EBinop(op, e1, e2):
        inSwitchBinop = true;

        // Evaluate the binop expression to get the switch value.
        curSwitchBinopValue = evalSwitchBinop(e1);

        if (op == '=>')
        {
          switch (Tools.expr(e2))
          {
            // Wildcard match, automatically return true.
            case EIdent('_'):
              return true;
            default:
              // We can actually just simply go back to using this since all other cases work well for this!
              return evalSwitchCase(curSwitchBinopValue, valExpr);
          }
        }
        else
        {
          var exprToUse:Expr = switch (Tools.expr(e2))
          {
            case EIdent('_'): valExpr;
            default: e2;
          }

          var val2:Dynamic = expr(exprToUse);
          return switch (op)
          {
            case '==': evalSwitchCase(curSwitchBinopValue, exprToUse);
            case '!=': !evalSwitchCase(curSwitchBinopValue, exprToUse);
            case '<':  curSwitchBinopValue < val2;
            case '<=': curSwitchBinopValue <= val2;
            case '>': curSwitchBinopValue > val2;
            case '>=': curSwitchBinopValue >= val2;
            default: false;
          }
        }
      default:
        var caseVal = expr(v);
        if (caseVal == val)
          return true;
    }
    return false;
  }

  function evalSwitchBinop(v:Expr):Dynamic
  {
    switch (Tools.expr(v))
    {
      case EParent(e):
        return evalSwitchBinop(e);
      case EBinop(op, e1, e2):
        if (op == '=>')
        {
          // Evaluate the first expression first and set the value.
          // As `_` will be the result of this incase the next second expression uses it.
          switch (Tools.expr(e1))
          {
            case EBinop(_, _, _):
              curSwitchBinopValue = evalSwitchBinop(e1);
            default:
              curSwitchBinopValue = expr(v);
          }
          return evalSwitchBinop(e2);
        }
        return expr(v);
      default:
        return expr(v);
    }
  }

  function evalSwitchObject(e:Expr, val:Dynamic, ?localBindings:Map<String, LocalVar>):{match:Bool, ?locals:Map<String, LocalVar>}
  {
    var isObject:Bool = false;
    var arrayExpr:Array<Expr> = [];
    var objects:Array<{name:String, e:Expr}> = [];
    var length:Int = 0;

    switch (Tools.expr(e))
    {
      case EArrayDecl(entries):
        arrayExpr = entries.copy();
        length = entries.length;

        if (!(val is Array && val.length == entries.length))
          return {match: false};
      case EObject(fl):
        isObject = true;
        objects = fl.copy();
        length = fl.length;

        if (!Reflect.isObject(val))
          return {match: false, locals: []};
      default:
    }

    // Ditto above but instead for named objects.
    var localBounds:Map<String, LocalVar> = [];
    for (k => v in localBindings ?? [])
      localBounds.set(k, v);

    function setLocalVar(name:String, v:Dynamic):Void
    {
      if (localBounds.exists(name))
      {
        error(EMultipleBoundVariable(v));
      }
      else if (name != '_')
      {
        // This is a bound wildcard variable.
        // We'll add it to the local scope for if the user continues to use it inside the match case.
        localBounds.set(name, {r: v});
      }
    }

    for (i in 0...length)
    {
      var indexVal:Dynamic = null;
      var e:Expr = null;
      if (isObject)
      {
        var name:String = objects[i].name;
        indexVal = Reflect.field(val, name);
        e = objects[i].e;
      }
      else
      {
        indexVal = val[i];
        e = arrayExpr[i];
      }
      switch (Tools.expr(e))
      {
        case EIdent(v):
          setLocalVar(v, indexVal);
        case EArrayDecl(entries):
          var result = evalSwitchObject(e, indexVal, localBounds);
          if (!result.match)
            return {match: false}

          // Retrieve the local var bindings from the array val.
          for (k => v in result.locals ?? [])
            setLocalVar(k, v.r);

        case EObject(fl):
          var result = evalSwitchObject(e, indexVal, localBounds);
          if (!result.match)
            return {match: false};

          // Retrieve the local var bindings from the object val.
          for (k => v in result.locals ?? [])
            setLocalVar(k, v.r);

        default:
          if (indexVal != expr(e))
          {
            return {match: false};
          }
      }
    }
    return {match: true, locals: localBounds};
  }

  /**
   * The dotted path an expression spells out, if it is nothing but identifiers.
   */
  function dottedPath(e:Expr):Null<String>
  {
    switch (Tools.expr(e))
    {
      case EIdent(id):
        return id;
      case EField(sub, field):
        var head:Null<String> = dottedPath(sub);
        return head == null ? null : '$head.$field';
      default:
        return null;
    }
  }

  /**
   * The object a field access reads from, allowing for a type written out in full.
   */
  function fieldTarget(e:Expr):Dynamic
  {
    try
    {
      return expr(e);
    }
    catch (err:Expr.Error)
    {
      var path:Null<String> = dottedPath(e);
      if (path == null) throw err;

      var type:Null<Dynamic> = resolveDottedPath(path);
      if (type == null) throw err;

      return type;
    }
  }

  /**
   * A type named by its full path rather than imported first.
   * The blacklist applies exactly as it does to an import.
   */
  public function resolveDottedPath(path:String):Null<Dynamic>
  {
    if (PolymodScriptClass.importOverrides.exists(path))
    {
      if (PolymodScriptClass.backwardsCompatibilityImports.exists(path))
      {
        backwardsCompatibilityImport(path);
      }

      var alias:Null<Class<Dynamic>> = PolymodScriptClass.importOverrides.get(path);
      if (alias == null) error(EBlacklistedModule(path));
      return alias;
    }

    if (PolymodScriptClass.abstractClassImpls.exists(path)) return PolymodScriptClass.abstractClassImpls.get(path);

    var enumResult = PolymodEnum.tryBuild(path);
    if (enumResult != null) return enumResult;

    var scriptedInterface = PolymodStaticInterfaceReference.tryBuild(path);
    if (scriptedInterface != null) return scriptedInterface;

    var scripted = PolymodStaticClassReference.tryBuild(path);
    if (scripted != null) return scripted;

    var cls:Null<Class<Dynamic>> = PolymodScriptClass.classTypedefs.get(path) ?? Type.resolveClass(path);

    #if POLYMOD_WHITE_LIST
    var clsName = cls == null ? '' : Type.getClassName(cls);
    if (#if POLYMOD_CPPIA !PolymodCppiaClassReference.hasCppiaClass(clsName) && #end !PolymodScriptClass.importWhitelist.contains(clsName) && clsName != '')
    {
      error(EBlacklistedModule(path));
      return null;
    }
    #end

    #if POLYMOD_CPPIA
    if (cls != null && PolymodCppiaClassReference.isInactiveCppiaClass(path)) cls = null;
    #end
    if (cls != null) return cls;

    return PolymodScriptClass.enumTypedefs.get(path) ?? Type.resolveEnum(path);
  }

  function getIdent(e:Expr):Null<String>
  {
    switch (Tools.expr(e))
    {
      case EIdent(v):
        return v;
      default:
        return null;
    }
  }

  function doWhileLoop(econd:Expr, bodyFn:Void->Void):Void
  {
    var old = declared.length;
    do
    {
      if (!loopRun(bodyFn)) break;
    } while (isTrue(expr(econd)));
    restore(old);
  }

  function whileLoop(econd:Expr, bodyFn:Void->Void):Void
  {
    var old = declared.length;
    while (isTrue(expr(econd)))
    {
      if (!loopRun(bodyFn)) break;
    }
    restore(old);
  }

  function makeIterator(v:Dynamic):Iterator<Dynamic>
  {
    if (v == null) error(EInvalidIterator(v));
    if (v.iterator != null)
    {
      try
      {
        #if hl
        // HL is a bit weird with iterators with arguments
        v = Reflect.callMethod(v, v.iterator, []);
        #else
        v = v.iterator();
        #end
      }
      catch (e:Dynamic)
      {
      };
    }
    if (Std.isOfType(v, Array))
    {
      v = new ArrayIterator(v);
    }
    if (v.hasNext == null || v.next == null)
    {
      error(EInvalidIterator(v));
    }
    return v;
  }

  function makeKeyValueIterator(v:Dynamic):KeyValueIterator<Dynamic, Dynamic>
  {
    #if js
    // don't use try/catch (very slow)
    if (v is Array) return (v : Array<Dynamic>).keyValueIterator();
    if (v.keyValueIterator != null) v = v.keyValueIterator();
    #else
    try
      v = v.keyValueIterator()
    catch (e:Dynamic)
    {
    };
    #end
    if (v.hasNext == null || v.next == null) error(EInvalidIterator(v));
    return v;
  }

  function forLoop(n:String, it:Expr, bodyFn:Void->Void):Void
  {
    var old = declared.length;
    declared.push({
      n: n,
      old: locals.get(n)
    });
    var it = makeIterator(expr(it));
    while (it.hasNext())
    {
      locals.set(n, {
        r: it.next()
      });
      if (!loopRun(bodyFn)) break;
    }
    restore(old);
  }

  function forKeyValueLoop(vk:String, vv:String, it:Expr, bodyFn:Void->Void):Void
  {
    var old = declared.length;
    declared.push({
      n: vk,
      old: locals.get(vk)
    });
    declared.push({
      n: vv,
      old: locals.get(vv)
    });
    var it = makeKeyValueIterator(expr(it));
    while (it.hasNext())
    {
      var v = it.next();
      locals.set(vk, {
        r: v.key
      });
      locals.set(vv, {
        r: v.value
      });
      if (!loopRun(bodyFn)) break;
    }
    restore(old);
  }

  inline function loopRun(f:Void->Void):Bool
  {
    var cont:Bool = true;
    try
    {
      f();
    }
    catch (err:Stop)
    {
      switch (err)
      {
        case SContinue:
        case SBreak:
          cont = false;
        case SReturn:
          throw err;
      }
    }
    return cont;
  }

  inline function isMap(o:Dynamic):Bool
  {
    return (o is IMap);
  }

  inline function getMapValue(map:Dynamic, key:Dynamic):Dynamic
  {
    return cast(map, haxe.Constraints.IMap<Dynamic, Dynamic>).get(key);
  }

  inline function setMapValue(map:Dynamic, key:Dynamic, value:Dynamic):Void
  {
    cast(map, haxe.Constraints.IMap<Dynamic, Dynamic>).set(key, value);
  }

  function makeMap(keys:Array<Dynamic>, values:Array<Dynamic>, ?typeHint:CType):Null<Dynamic>
  {
    if (keys.length != values.length)
      error(ECustom('The map keys and values must have the same number of elements'));

    if (typeHint != null && keys.length + values.length == 0)
      return makeMapEmpty(typeHint);

    var isAllString:Bool = true;
    var isAllInt:Bool = true;
    var isAllObject:Bool = true;
    var isAllEnum:Bool = true;
    for (key in keys)
    {
      isAllString = isAllString && (key is String);
      isAllInt = isAllInt && (key is Int);
      isAllObject = isAllObject && Reflect.isObject(key);
      isAllEnum = isAllEnum && Reflect.isEnumValue(key);
    }
    if (isAllInt)
    {
      var m = new Map<Int, Dynamic>();
      for (i => key in keys) m.set(key, values[i]);
      return m;
    }
    if (isAllString)
    {
      var m = new Map<String, Dynamic>();
      for (i => key in keys) m.set(key, values[i]);
      return m;
    }
    if (isAllEnum)
    {
      var m = new haxe.ds.EnumValueMap<Dynamic, Dynamic>();
      for (i => key in keys) m.set(key, values[i]);
      return m;
    }
    if (isAllObject)
    {
      var m = new Map<
        {}, Dynamic>();
      for (i => key in keys) m.set(key, values[i]);
      return m;
    }
    error(ECustom("Invalid map keys " + keys));
    return null;
  }

  function checkPrivateAccess(o:Dynamic, f:String):Bool
  {
    // If we're in a private access block, automatically allow it.
    if (inPrivateAccess && !inNoPrivateAccess)
      return true;

    if (checkAccessControl(o, f))
      return true;

    // First, script classes.
    if (Std.isOfType(o, PolymodStaticClassReference))
    {
      var ref:PolymodStaticClassReference = cast(o, PolymodStaticClassReference);

      // We are retrieving this field within the same script class context.
      if (ref.cls == getClassDecl())
        return true;

      var field:Null<FieldDecl> = PolymodScriptClass.scriptInterp.getScriptClassStaticFieldDecl(ref.getFullyQualifiedName(), f);
      if (field != null && field.access.contains(APrivate))
      {
        return false;
      }
    }
    else if (Std.isOfType(o, PolymodScriptClass))
    {
      // We use the topASC value when checking script classes
      // As there's a chance the function we're referencing wasn't found in the parent but in a superclass instead.
      var ref:PolymodAbstractScriptClass = cast(o, PolymodAbstractScriptClass).getMostTopASC();
      var proxyTopASC:PolymodAbstractScriptClass = _proxy?.getMostTopASC();
      var clsName:String = proxyTopASC?.fullyQualifiedName ?? getClassFullyQualifiedName();

      if (ref.fullyQualifiedName == clsName)
        return true;

      // If this script class shares the same superclasses with this class we're in (inheritance) then we can access it if the field is any of those.
      var superClasses:Array<String> = PolymodScriptClass.getSuperClasses(proxyTopASC?._c ?? getClassDecl()) ?? [];
      var inheritatedSuperClasses:Array<String> = [ref.fullyQualifiedName].concat(PolymodScriptClass.getSuperClasses(ref._c)).filter((superCls:String) -> return superClasses.contains(superCls));

      var superClass:Dynamic = ref.superClass;
      while (superClass != null)
      {
        if (Std.isOfType(superClass, PolymodScriptClass))
        {
          var scriptCls:PolymodScriptClass = cast(superClass, PolymodScriptClass);
          if (inheritatedSuperClasses.contains(scriptCls.fullyQualifiedName))
          {
            var fieldDecl = scriptCls.findField(f);
            if (fieldDecl != null && fieldDecl.access.contains(APrivate))
            {
              return true;
            }
          }
          superClass = superClass.superClass;
        }
        else
        {
          var superClsName:String = Util.getTypeNameOf(superClass);
          if (inheritatedSuperClasses.contains(superClsName))
          {
            if (PolymodFinalMacro.getPrivateFieldsOf(superClsName).contains(f))
            {
              return true;
            }
          }
          superClass = Type.getSuperClass(superClass);
        }
      }

      // Regular check the script class itself has within the script class itself.
      var fieldDecl:Null<FieldDecl> = ref.findField(f);
      if (fieldDecl != null && fieldDecl.access.contains(APrivate))
      {
        return false;
      }
    }
    else if (Std.isOfType(o, PolymodStaticAbstractReference))
    {
      // Abstracts can't have private instance fields.
      return true;
    }
    else
    {
      // We're checking for fields from within a regular class.
      var superClasses:Array<String> = PolymodScriptClass.getSuperClasses(_proxy?.getMostTopASC()._c ?? getClassDecl()) ?? [];
      var inheritatedSuperClasses:Array<String> = [Util.getTypeNameOf(o)].concat(Util.getSuperClasses(o) ?? []).filter((superCls:String) -> return superClasses.contains(superCls));

      for (cls in inheritatedSuperClasses)
      {
        if (PolymodFinalMacro.getPrivateFields(cls).contains(f))
        {
          return true;
        }
      }

      // Check from within the class itself.
      if (PolymodFinalMacro.getPrivateFieldsOf(o).contains(f))
      {
        return false;
      }
    }

    return true;
  }

  function checkAccessControl(o:Dynamic, f:String):Bool
  {
    var objClsName:Null<String> = Util.getScriptClassName(o) ?? Util.getTypeNameOf(o);
    var objPack:String = (objClsName.split('.').slice(0, -1).join('.')) ?? '';
    var clsName:String = getClassFullyQualifiedName();
    var clsPack:String = getClassDecl()?.pkg?.join('.') ?? '';

    // Let's go through the @:allow & @:access list and see if this class has access to this class.
    // A field will be allowed of use if the class is allowed, or the field itself from the class is allowed (If the value is `null`).
    var accessList:Null<ClassAccessControl> = accessMetadataControlList.get(clsName);

    if (accessList != null)
    {
      // First, class metadata for `@:access`.
      if (accessList.cls != null)
      {
        // Check for if this class has access to a package from its @:access metadata list.
        for (pkg in accessList.cls.pkg ?? [])
        {
          if (pkg == objPack) return true;
        }

        // Check if the general class metadata is allowing for this field to be accessed.
        var clsAccessList = accessList.cls.access ?? [];
        if (clsAccessList.exists(objClsName) && clsAccessList.get(objClsName) == null || clsAccessList.get(objClsName).contains(f))
          return true;
      }

      // Next, check for field metadata for `@:access`.
      if ((accessList.fields?.exists(this.currentFunction) != null) ?? false)
      {
        var funcAccessControl:AccessControl = accessList.fields.get(this.currentFunction);

        for (pkg in funcAccessControl.pkg ?? [])
        {
          if (pkg == objPack) return true;
        }

        var fieldsAccessList = funcAccessControl.access ?? [];
        if (fieldsAccessList.exists(objClsName))
        {
          // Check if the general class metadata is allowing for this field to be accessed.
          if (fieldsAccessList.get(objClsName) == null || fieldsAccessList.get(objClsName).contains(f))
            return true;
        }
      }
    }

    // Check the @:allow metadata list now.
    // We check through the object class as that's the one that'll have the data for us.
    var allowList:Null<ClassAccessControl> = allowMetadataControlList.get(objClsName);
    if (allowList != null)
    {
      // Check class metadata for `@:allow` first.
      if (allowList.cls != null)
      {
        // If this class implements one of the interfaces here, it's allowed.
        if (allowList.cls.interfacePackage != null)
        {
          var implementedInterfaces:Array<String> = PolymodScriptClass.classesExtendingInterfaces.get(clsName) ?? [];
          for (interfacePack in allowList.cls.interfacePackage)
          {
            if (implementedInterfaces.contains(interfacePack))
              return true;
          }
        }

        // Check for same parent packages.
        for (pkg in allowList.cls.pkg ?? [])
        {
          if (pkg == clsPack) return true;
        }

        // Check if the following class we're trying to access has allowed our function or class to be accessed.
        if (allowList.cls.access?.exists(clsName) ?? false)
        {
          var allowList = allowList.cls.access.get(clsName);
          if (allowList == null || allowList.contains(this.currentFunction))
            return true;
        }
      }

      // Check the allow list for the field itself we're accessing.
      if (allowList.fields?.exists(f) ?? false)
      {
        var fieldAccessControl:AccessControl = allowList.fields.get(f);

        // Likewise, check to see if we're dealing with an access control interface, package, or general class/field access.
        if (fieldAccessControl.interfacePackage != null)
        {
          var implementedInterfaces:Array<String> = PolymodScriptClass.classesExtendingInterfaces.get(clsName) ?? [];
          for (interfacePack in fieldAccessControl.interfacePackage)
          {
            if (implementedInterfaces.contains(interfacePack))
              return true;
          }
        }

        for (pkg in fieldAccessControl.pkg ?? [])
        {
          if (pkg == clsPack) return true;
        }

        var fieldAllowList:Map<String, Array<String>> = fieldAccessControl.access ?? [];
        if (fieldAllowList.exists(clsName) && (fieldAllowList.get(clsName) == null || fieldAllowList.get(clsName).contains(this.currentFunction)))
        {
          return true;
        }
      }
    }
    return false;
  }

  function get(o:Dynamic, f:String):Null<Dynamic>
  {
    if (o == null)
    {
      if (nullSafeAccess) return null;
      error(ENullObjectReference(f));
    }

    // Patch hooks are internal, scripts go through polymod.patch.Patches instead.
    if (polymod.patch.Patches.isHiddenField(f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    // Apply import aliases and blacklist to resolved classes.
    if (Std.isOfType(o, Class))
    {
      var clsName:String = Type.getClassName(o);
      if (PolymodScriptClass.importOverrides.exists(clsName))
      {
        o = PolymodScriptClass.importOverrides.get(clsName);
        if (o == null)
        {
          error(EBlacklistedModule(clsName));
          return null;
        }
      }

      // Remap static fields and apply target class alias if set.
      if (PolymodScriptClass.staticFieldOverrides.exists(o))
      {
        var fieldOverrides = PolymodScriptClass.staticFieldOverrides.get(cast o);
        if (fieldOverrides != null && fieldOverrides.exists(f))
        {
          var fieldOverride = fieldOverrides.get(f);
          if (fieldOverride != null)
          {
            f = fieldOverride.aliasName ?? f;
            o = fieldOverride.aliasClass ?? o;
          }
        }
      }
    }

    // Override Std.isOfType to get our own function.
    if (o == Std && f == 'isOfType')
    {
      return PolymodScriptClass.isOfType;
    }

    var oCls:String = Util.getTypeNameOf(o);

    // Backwards compatibility for scripts using HScriptedClass.init
    // isHScriptedClass(o) only works with class instances
    // so we look for a specific field to double-check the type
    if ((f == 'init' || f == 'scriptInit') && o._isHScriptedClass && PolymodScriptClass.hscriptedClassesImpls.contains(oCls))
    {
      return Reflect.makeVarArgs((args:Array<Dynamic>) -> return o.scriptInit(args[0], args.slice(1)));
    }

    #if POLYMOD_STRICT_SYNTAX
    if (!checkPrivateAccess(o, f))
    {
      error(EPrivateField(f));
      return null;
    }
    #end

    // Check if the field is a blacklisted static field.
    if (PolymodScriptClass.blacklistedStaticFields.exists(o) && PolymodScriptClass.blacklistedStaticFields.get(o).contains(f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    // Check for script class blacklisted fields.
    var oScriptCls:Null<String> = Util.getScriptClassName(o);
    if (isBlacklistedScriptField(oScriptCls, f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    checkTypeForDeprecation(oScriptCls);
    checkFieldForDeprecation(oScriptCls, f);

    // If not, check if it is a blacklisted instance field.
    if (oCls.length > 0 && oCls != 'Object')
    {
      if (PolymodScriptClass.blacklistedInstanceFieldsOf(oCls).contains(f))
      {
        error(EBlacklistedField(f));
        return null;
      }
    }

    if (f == "new" && (o is Class || o is PolymodStaticClassReference))
    {
      return Reflect.makeVarArgs((args:Array<Dynamic>) -> {
      if (o is Class)
        return Type.createInstance(cast o, args);
      else
        return cast(o, PolymodStaticClassReference).instantiate(args);
      });
    }

    #if html5
    if (o == Math)
    {
      switch (f)
      {
        case "NaN": return Math.NaN;
        case "POSITIVE_INFINITY": return Math.POSITIVE_INFINITY;
        case "NEGATIVE_INFINITY": return Math.NEGATIVE_INFINITY;
        default:
      }
    }
    #end

    checkHasField(o, f);

    // Otherwise, we assume the field is fine to use.
    if (Std.isOfType(o, PolymodStaticAbstractReference))
    {
      var ref:PolymodStaticAbstractReference = cast(o, PolymodStaticAbstractReference);

      return ref.getField(f);
    }
    else if (Std.isOfType(o, PolymodStaticClassReference))
    {
      var ref:PolymodStaticClassReference = cast(o, PolymodStaticClassReference);

      return ref.getField(f, inBypassAccessor);
    }
    else if (Std.isOfType(o, PolymodEnum))
    {
      var ref:PolymodEnum = cast(o, PolymodEnum);

      return ref.getField(f);
    }
    else if (Std.isOfType(o, PolymodScriptClass))
    {
      var proxy:PolymodAbstractScriptClass = cast(o, PolymodScriptClass);
      if (proxy.fieldExists(f))
      {
        proxy.inBypassAccessor = inBypassAccessor;
        return proxy.fieldRead(f);
      }
      else if (proxy.superClass != null && proxy.superHasField(f))
      {
        if (Std.isOfType(proxy.superClass, PolymodScriptClass))
        {
          var superClass:PolymodAbstractScriptClass = cast(proxy.superClass, PolymodScriptClass);
          superClass.inBypassAccessor = inBypassAccessor;
          return superClass.fieldRead(f);
        }

        if (inBypassAccessor) return Reflect.field(proxy.superClass, f);
        else
          return Reflect.getProperty(proxy.superClass, f);
      }
      else
      {
        try
        {
          return proxy.resolveField(f, inBypassAccessor);
        }
        catch (e:Dynamic)
        {
        }

        // If we're here, the field doesn't exist on the proxy.
        error(EUnknownVariable(f));
      }
    }
    else if (isHScriptedClass(o))
    {
      if (o.scriptGet != null)
      {
        if (o._asc != null) o._asc.inBypassAccessor = inBypassAccessor;
        return o.scriptGet(f);
      }

      error(EInvalidScriptedVarGet(f));
    }
    #if (hl && haxe4)
    else if (Std.isOfType(o, Enum))
    {
      try
      {
        return (o : Enum<Dynamic>).createByName(f);
      }
      catch (e)
      {
        error(EInvalidAccess(f));
      }
    }
    #end

    #if js
    if (Std.isOfType(o, Class) && Reflect.hasField(o, f))
    {
      return untyped o[f];
    }
    #end

    // Default behavior
    if (inBypassAccessor)
    {
      return Reflect.field(o, f);
    }
    else
    {
      #if hl
      // On HL, hasField on properties returns true but Reflect.field
      // might return null so we have to check if a getter exists too.
      // This happens mostly when the programmer mistakenly makes the field access (get, null) instead of (get, never)
      return Reflect.getProperty(o, f);
      #else
      if (Reflect.hasField(o, f))
      {
        return Reflect.field(o, f);
      }
      else
      {
        try
        {
          return Reflect.getProperty(o, f);
        }
        catch (e:Dynamic)
        {
          return Reflect.field(o, f);
        }
      }
      #end
    }
  }

  function set(o:Dynamic, f:String, v:Dynamic):Null<Dynamic>
  {
    if (o == null)
    {
      if (nullSafeAccess) return v;
      error(ENullObjectReference(f));
    }

    // Patch hooks are internal, scripts go through polymod.patch.Patches instead.
    if (polymod.patch.Patches.isHiddenField(f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    // Apply import aliases and blacklist to resolved classes.
    if (Std.isOfType(o, Class))
    {
      var clsName:String = Type.getClassName(o);
      if (PolymodScriptClass.importOverrides.exists(clsName))
      {
        o = PolymodScriptClass.importOverrides.get(clsName);
        if (o == null)
        {
          error(EBlacklistedModule(clsName));
          return null;
        }
      }

      // Remap static fields and apply target class alias if set.
      if (PolymodScriptClass.staticFieldOverrides.exists(o))
      {
        var fieldOverrides = PolymodScriptClass.staticFieldOverrides.get(cast o);
        if (fieldOverrides != null && fieldOverrides.exists(f))
        {
          var fieldOverride = fieldOverrides.get(f);
          if (fieldOverride != null)
          {
            f = fieldOverride.aliasName ?? f;
            o = fieldOverride.aliasClass ?? o;
          }
        }
      }
    }

    var oCls:String = Util.getTypeNameOf(o);

    #if POLYMOD_STRICT_SYNTAX
    if (!checkPrivateAccess(o, f))
    {
      error(EPrivateField(f));
      return null;
    }
    #end

    // Check if the field is a blacklisted static field.
    if (PolymodScriptClass.blacklistedStaticFields.exists(o) && PolymodScriptClass.blacklistedStaticFields.get(o).contains(f))
    {
      Polymod.error(SCRIPTED_CLASS_BLACKLISTED_FIELD, 'Class field ${oCls}.${f} is blacklisted and cannot be used in scripts.', SCRIPT_RUNTIME);
      return null;
    }

    // If not, check if it is a blacklisted instance field.
    if (oCls.length > 0 && oCls != 'Object')
    {
      if (PolymodScriptClass.blacklistedInstanceFieldsOf(oCls).contains(f))
      {
        Polymod.error(SCRIPTED_CLASS_BLACKLISTED_FIELD, 'Class field ${oCls}.${f} is blacklisted and cannot be used in scripts.', SCRIPT_RUNTIME);
        return null;
      }
    }

    // Check for script class blacklisted.
    var oScriptCls:Null<String> = Util.getScriptClassName(o);
    if (isBlacklistedScriptField(oScriptCls, f))
    {
      error(EBlacklistedField(f));
      return null;
    }

    var calledFromClass = inSuperChain(o);
    
    checkHasField(o, f);

    // Otherwise, we assume the field is fine to use.
    if (Std.isOfType(o, PolymodStaticAbstractReference))
    {
      var ref:PolymodStaticAbstractReference = cast(o, PolymodStaticAbstractReference);

      try
      {
        return ref.setField(f, v);
      }
      catch (e:Dynamic)
      {
        error(EInvalidAccess(f));
      }
    }
    else if (Std.isOfType(o, PolymodStaticClassReference))
    {
      var ref:PolymodStaticClassReference = cast(o, PolymodStaticClassReference);

      try
      {
        return ref.setField(f, v, inBypassAccessor);
      }
      catch (e:Dynamic)
      {
        error(EInvalidAccess(f));
      }
    }
    else if (Std.isOfType(o, PolymodScriptClass))
    {
      var proxy:PolymodAbstractScriptClass = cast(o, PolymodScriptClass);
      if (proxy.fieldExists(f))
      {
        proxy.inBypassAccessor = inBypassAccessor;
        proxy.calledFromClass = calledFromClass;
        return proxy.fieldWrite(f, v);
      }
      else if (proxy.superClass != null && proxy.superHasField(f))
      {
        if (Std.isOfType(proxy.superClass, PolymodScriptClass))
        {
          var superClass:PolymodAbstractScriptClass = cast(proxy.superClass, PolymodScriptClass);
          superClass.inBypassAccessor = inBypassAccessor;
          superClass.calledFromClass = calledFromClass;
          return superClass.fieldWrite(f, v);
        }

        set(proxy.superClass, f, v);
      }
      else
      {
        error(EUnknownVariable(f));
      }
      return v;
    }
    else if (isHScriptedClass(o))
    {
      if (o.scriptSet != null)
      {
        if (o._asc != null)
        {
          o._asc.inBypassAccessor = inBypassAccessor;
          o._asc.calledFromClass = calledFromClass;
        }
        return o.scriptSet(f, v);
      }

      error(EInvalidScriptedVarSet(f));
    }

    #if js
    if (Std.isOfType(o, Class) && Reflect.hasField(o, f))
    {
      untyped o[f] = v;
      return v;
    }
    #end

    try
    {
      PolymodAbstractScriptClass.setClassObjectField(o, f, v, inBypassAccessor, calledFromClass);
    }
    catch (e)
    {
      if (e.message.startsWith('Cannot set final '))
      {
        error(EInvalidFinalSet(f));
      }
      else if (e.message.startsWith('Cannot set private '))
      {
        error(EInvalidPropSet(f));
      }
      else
      {
        error(EInvalidAccess(f));
      }
    }
    return v;
  }

  function inSuperChain(obj:Dynamic):Bool
  {
    if (obj == null) return false;

    if (isHScriptedClass(obj)) obj = obj._asc;

    var objName:String = null;

    if (obj is PolymodScriptClass || obj is PolymodStaticClassReference)
    {
      objName = Util.getScriptClassName(obj);
    }
    else
    {
      objName = obj is String ? obj : Util.getTypeNameOf(obj);
    }

    return PolymodScriptClass.getSuperClasses(getClassDecl()).contains(objName) || objName == getClassFullyQualifiedName();
  }

  inline function isHScriptedClass(o:Dynamic):Bool
  {
    return Std.isOfType(o, HScriptedClass) || (o != null && o._asc != null);
  }

  function checkHasField(o:Dynamic, f:String):Void
  {
    var typeName:String = Util.getTypeNameOf(o);

    if (typeName == "Object") return;

    var fieldsList:Array<String> = [];

    if (o is PolymodScriptClass)
    {
      fieldsList = cast(o, PolymodScriptClass).getAllFields();
      typeName = Util.getScriptClassName(o);
    }
    else if (o is PolymodStaticClassReference)
    {
      typeName = Util.getScriptClassName(o);
      fieldsList = PolymodScriptClass.getScriptClassStaticFields(typeName);
    }
    else if (o is PolymodEnum)
    {
      var enm:PolymodEnum = cast o;
      typeName = enm.getFullName();
      fieldsList = enm.getAllFields();
    }
    else if (o is PolymodStaticAbstractReference)
    {
      var absRef:PolymodStaticAbstractReference = cast o;
      typeName = absRef.absName;
      fieldsList = absRef.getAllFields();
    }
    else if (o is Class || o is Enum)
    {
      // Some classes (such as Math on certain targets) expose fields via Reflect.field even when omitted by Type.getClassFields.
      if (Reflect.field(o, f) != null) return;

      if (o is Class)
      {
        fieldsList = PolymodAbstractScriptClass.retrieveClassFields(o);
      }
      else
      {
        fieldsList = Type.getEnumConstructs(o);
      }
    }
    else
    {
      if (isHScriptedClass(o) && o._asc != null)
      {
        typeName = Util.getScriptClassName(o._asc);
        fieldsList = o._asc.getAllFields();
      }
      else fieldsList = PolymodAbstractScriptClass.retrieveClassObjectFields(o);
    }

    if (fieldsList.contains(f)) return;

    error(EUnknownField(typeName, f, suggestField(f, fieldsList)));
  }

  function suggestField(name:String, candidates:Array<String>):Null<String>
  {
    if (name == null || name.length == 0 || candidates == null || candidates.length == 0) return null;

    var bestMatch:Null<String> = null;
    var bestScore:Int = 0x7FFFFFFF;
    var lowerName:String = name.toLowerCase();
    var maxAllowed:Int = if (name.length <= 4) 1 else Std.int(Math.min(4, Math.max(2, Math.floor(name.length * 0.4))));

    for (candidate in candidates)
    {
      if (candidate == null || candidate == name) continue;

      // Avoid matching tiny 1-char fields like "x" or "y" against short typos like "se"
      if (name.length <= 2 && candidate.length <= 2) continue;
      if (Math.abs(name.length - candidate.length) > maxAllowed) continue;

      var dist:Int = editDistance(lowerName, candidate.toLowerCase());
      if (dist == 0 && name != candidate) dist += 1;

      if (dist <= maxAllowed && dist < bestScore)
      {
        bestScore = dist;
        bestMatch = candidate;
      }
    }

    return bestMatch;
  }

  /**
   * Computes the edit distance between two strings (used to suggest
   * the closest field name on typos).
   *
   * Based on the Levenshtein distance algorithm (Wagner-Fischer):
   * https://en.wikipedia.org/wiki/Levenshtein_distance
   */
  function editDistance(a:String, b:String):Int
  {
    var lenA:Int = a.length;
    var lenB:Int = b.length;
    if (lenA == 0) return lenB;
    if (lenB == 0) return lenA;

    var prev:Array<Int> = [for (j in 0...lenB + 1) j];
    var curr:Array<Int> = [for (_ in 0...lenB + 1) 0];

    for (i in 1...lenA + 1)
    {
      curr[0] = i;
      var ca:Int = a.charCodeAt(i - 1);
      for (j in 1...lenB + 1)
      {
        var cb:Int = b.charCodeAt(j - 1);
        var cost:Int = (ca == cb) ? 0 : 1;
        var del:Int = prev[j] + 1;
        var ins:Int = curr[j - 1] + 1;
        var sub:Int = prev[j - 1] + cost;

        var minVal:Int = del < ins ? del : ins;
        if (sub < minVal) minVal = sub;
        curr[j] = minVal;
      }
      var tmp = prev;
      prev = curr;
      curr = tmp;
    }

    return prev[lenB];
  }

  public function registerModules(module:Array<ModuleDecl>, ?origin:String = "hscript"):Void
  {
    var isImportFile:Bool = (new haxe.io.Path(origin).file == "import");

    var pkg:Array<String> = null;
    var imports:Map<String, ClassImport> = [];
    var importsToValidate:Map<String, ClassImport> = [];
    var usings:Map<String, ClassImport> = [];
    var usingsToValidate:Map<String, ClassImport> = [];

    // Don't add the default imports to import.hx since they're added to other script classes anyway.
    if (!isImportFile)
    {
      for (importPath => importClass in PolymodScriptClass.defaultImports)
      {
        var splitPath = importPath.split('.');
        var clsName = splitPath[splitPath.length - 1];

        imports.set(clsName, {
          name: clsName,
          pkg: splitPath.slice(0, splitPath.length - 1),
          fullPath: importPath,
          cls: importClass,
          isDefault: true
        });
      }

      for (usingPath => usingClass in PolymodScriptClass.defaultUsings)
      {
        var splitPath = usingPath.split('.');
        var clsName = splitPath[splitPath.length - 1];

        usings.set(usingPath, {
          name: clsName,
          pkg: splitPath.slice(0, splitPath.length - 1),
          fullPath: usingPath,
          cls: usingClass,
          isDefault: true
        });
      }
    }

    for (decl in module)
    {
      switch (decl)
      {
        case DPackage(path):
          pkg = path;
        case DImport(path, star, name):
          if (star)
          {
            if (path.length == 0) continue; // Disallow wildcards imports with no package.
            if ((importsToValidate.get(path.join('.'))?.wildcard) ?? false) continue; // Don't add duplicate wildcards.

            var wildcardImport:ClassImport =
            {
              name: null,
              pkg: null,
              fullPath: path.join('.'),
              wildcard: true
            }

            if (isImportFile)
            {
              registerImportForPackage(pkg, wildcardImport);
              continue;
            }

            // We'll leave this as an import to be validated later.
            importsToValidate.set(wildcardImport.fullPath, wildcardImport);
          }
          else
          {
            var clsName:String = name != null ? name : path[path.length - 1];

            if (imports.exists(clsName))
            {
              var existing = imports.get(clsName);
              if (existing == null)
              {
                Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Scripted class ${clsName} is blacklisted and cannot be used in scripts.', SCRIPT_RUNTIME);
                continue;
              }
              else if (existing.fullPath == path.join('.'))
              {
                Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT, 'Scripted class ${clsName} has already been imported.', SCRIPT_RUNTIME);
                continue;
              }
            }

            var importedClass:ClassImport =
            {
              name: clsName,
              pkg: path.slice(0, path.length - 1),
              fullPath: path.join("."),
              field: false
            };

            if (!_scriptEnumDescriptors.exists(importedClass.fullPath))
            {
              if (resolveImportedClass(importedClass) && importedClass.cls == null && importedClass.enm == null && importedClass.abs == null)
              {
                if (path.length > 1)
                {
                  // Check if it's a static field import
                  var clsPath:String = importedClass.pkg.join('.');
                  var fldName:String = path[path.length - 1];
                  if (resolveImportedClass(importedClass, false, true))
                  {
                    var ref:Dynamic = importedClass.cls;
                    if (ref == null) ref = importedClass.enm;
                    if (ref == null) ref = importedClass.abs?.absImpl;

                    if (ref == null)
                    {
                      // Fallthrough for imports that fail to validate.
                      importsToValidate.set(importedClass.name, importedClass);
                      continue;
                    }

                    var classOverrides = PolymodScriptClass.staticFieldOverrides.get(ref);
                    var fieldOverride = classOverrides != null ? classOverrides.get(fldName) : null;
                    var targetRef:Dynamic = (fieldOverride != null && fieldOverride.aliasClass != null) ? fieldOverride.aliasClass : ref;
                    var targetFldName:String = (fieldOverride != null && fieldOverride.aliasName != null) ? fieldOverride.aliasName : fldName;

                    // Check if field or its property getter exists (on override target if mapped)
                    importedClass.field = Reflect.hasField(targetRef, targetFldName) ? true : Reflect.hasField(targetRef, 'get_${targetFldName}');
                    if (importedClass.field)
                    {
                      if (PolymodScriptClass.blacklistedStaticFields.get(targetRef)?.contains(targetFldName) ?? false)
                      {
                        Polymod.error(
                          SCRIPTED_CLASS_BLACKLISTED_MODULE,
                          'Static field $fldName from class $clsName is blacklisted and cannot be used in scripts.',
                          SCRIPT_RUNTIME
                        );
                        continue;
                      }

                      if (isImportFile)
                      {
                        registerImportForPackage(pkg, importedClass);
                        continue;
                      }

                      imports.set(importedClass.name, importedClass);
                      continue;
                    }
                    else if (ref != null)
                    {
                      if (_scriptTypedefs.exists(importedClass.fullPath) || isTypeName(fldName))
                      {
                        importsToValidate.set(importedClass.name, importedClass);
                        continue;
                      }
                      Polymod.error(
                        SCRIPTED_CLASS_UNRESOLVED_IMPORT,
                        'Could not import static field "$fldName": field does not exist in class "$clsPath".',
                        SCRIPT_RUNTIME
                      );
                      continue;
                    }
                  }
                  else
                  {
                    Polymod.error(
                      SCRIPTED_CLASS_BLACKLISTED_MODULE,
                      'Could not import static field "${fldName}" from class ${clsPath}: class is blacklisted.',
                      SCRIPT_RUNTIME
                    );
                    continue;
                  }
                }

                if (isImportFile)
                {
                  registerImportForPackage(pkg, importedClass);
                  continue;
                }

                // Polymod.error(SCRIPT_CLASS_MODULE_NOT_FOUND, 'Could not import class ${importedClass.fullPath}', SCRIPT_RUNTIME);
                // This could be a scripted type that hasn't been registered yet.
                importsToValidate.set(importedClass.name, importedClass);
                continue;
              }
            }

            if (isImportFile)
            {
              registerImportForPackage(pkg, importedClass);
              continue;
            }

            // Polymod.debug('Imported class ${importedClass.name} from ${importedClass.fullPath}');
            imports.set(importedClass.name, importedClass);
          }
        case DUsing(path):
          var clsName = path.join('.');

          if (usings.exists(clsName))
          {
            var existing = usings.get(clsName);
            if (existing == null)
            {
              Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Scripted class ${clsName} is blacklisted and cannot be used in scripts.', SCRIPT_RUNTIME);
              continue;
            }
            else if (existing.fullPath == path.join('.'))
            {
              Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT, 'Scripted class ${clsName} has already been used.', SCRIPT_RUNTIME);
              continue;
            }
          }

          var importedClass:ClassImport = {
            name: clsName,
            pkg: path.slice(0, path.length - 1),
            fullPath: path.join("."),
            cls: null,
            enm: null,
            abs: null
          };

          if (!_scriptEnumDescriptors.exists(importedClass.fullPath))
          {
            if (resolveImportedClass(importedClass, true) && importedClass.cls == null && importedClass.enm == null && importedClass.abs == null)
            {
              if (isImportFile)
              {
                registerImportForPackage(pkg, importedClass, true);
                continue;
              }

              // this could be a scripted class that hasn't been registered yet
              usingsToValidate.set(importedClass.name, importedClass);
              continue;
            }
          }

          if (isImportFile)
          {
            registerImportForPackage(pkg, importedClass, true);
            continue;
          }

          usings.set(importedClass.name, importedClass);
        case DClass(c):
          if (isImportFile) continue;

          var instanceFields = [];
          var staticFields = [];
          for (f in c.fields)
          {
            if (f.access.contains(AStatic))
            {
              staticFields.push(f);
            }
            else
            {
              instanceFields.push(f);
            }
          }

          var classDecl:ClassDecl = {
            imports: imports,
            importsToValidate: importsToValidate,
            usings: usings,
            usingsToValidate: usingsToValidate,
            pkg: pkg,
            name: c.name,
            params: c.params,
            meta: c.meta,
            isPrivate: c.isPrivate,
            extend: c.extend,
            implement: c.implement,
            fields: instanceFields,
            isExtern: c.isExtern,
            isFinal: c.isFinal,
            staticFields: staticFields,
          };
          registerScriptClassBlacklist(classDecl);
          registerScriptClass(classDecl);
          scriptClassOrigins.set(Util.getFullyQualifiedName(classDecl), origin);
        case DInterface(i):
          if (isImportFile) continue;

          var interfaceDecl:InterfaceDecl =
          {
            imports: imports,
            importsToValidate: importsToValidate,
            usings: usings,
            usingsToValidate: usingsToValidate,
            name: i.name,
            params: i.params,
            meta: i.meta,
            isPrivate: i.isPrivate,
            pkg: pkg,
            extend: i.extend,
            isExtern: i.isExtern,
            isFinal: i.isFinal,
            fields: i.fields,
          }
          registerScriptInterface(interfaceDecl);
        case DEnum(e):
          if (isImportFile) continue;

          if (pkg != null)
          {
            imports.set(e.name, {
              name: e.name,
              pkg: pkg,
              fullPath: pkg.join(".") + "." + e.name,
              cls: null,
              enm: null,
            });
          }

          var enumDecl:EnumDecl = {
            imports: imports,
            importsToValidate: importsToValidate,
            usings: usings,
            usingsToValidate: usingsToValidate,
            pkg: pkg,
            name: e.name,
            meta: e.meta,
            params: e.params,
            isPrivate: e.isPrivate,
            fields: e.fields,
          };

          registerScriptEnum(enumDecl);
        case DTypedef(t):
          if (isImportFile) continue;
          var prefix:String = (pkg != null && pkg.length > 0) ? pkg.join('.') + '.' : '';
          _scriptTypedefs.set(prefix + t.name, true);
          var moduleName:String = new haxe.io.Path(origin).file;
          if (moduleName != t.name) _scriptTypedefs.set(prefix + moduleName + '.' + t.name, true);
      }
    }
  }

  public function addModule(moduleContents:String, ?origin:String = "hscript")
  {
    var parser = new Parser();
    var decls = parser.parseModule(moduleContents, origin);
    registerModules(decls, origin);
  }

  public function validateClassMetadata():Void
  {
    var clsDecl:ClassDecl = getClassDecl() ?? return;
    var clsName:String = getClassFullyQualifiedName();

    var clsMeta = clsDecl.meta ?? [];
    for (meta in clsMeta)
    {
      switch (meta.name)
      {
        case ':allow', ':access':
          // These metadata will control class private field access without an error being thrown.
          var listToUse:SafeMap<ClassAccessControl> = meta.name == ':allow' ? allowMetadataControlList : accessMetadataControlList;

          var accessData:ClassAccessControl = listToUse.get(clsName) ?? {cls: null, fields: null};
          var accessControl:AccessControl = parseAccessMetadata(clsDecl, meta);

          if (accessData.cls != null)
          {
            // Append any interface packs.
            if (accessControl.interfacePackage != null)
            {
              accessData.cls.interfacePackage ??= [];
              for (pack in accessControl.interfacePackage)
              {
                accessData.cls.interfacePackage.push(pack);
              }
            }

            // Append any general packages.
            if (accessControl.pkg != null)
            {
              accessData.cls.pkg ??= [];
              for (pack in accessControl.pkg)
              {
                accessData.cls.pkg.push(pack);
              }
            }

            if (accessControl.access != null)
            {
              // Append the access control to the main one.
              for (clsName => fields in accessControl.access)
              {
                accessData.cls.access ??= [];
                var fieldsList:Array<String> = accessData.cls.access.get(clsName) ?? [];
                if (fields != null)
                {
                  for (f in fields)
                  {
                    if (!fieldsList.contains(f))
                      fieldsList.push(f);
                  }
                  accessData.cls.access.set(clsName, fieldsList);
                }
                else
                {
                  accessData.cls.access.set(clsName, null);
                }
              }
            }
          }
          else
          {
            accessData.cls = accessControl;
          }
          listToUse.set(clsName, accessData);
        case ':deprecation':
          var message:String = Printer.toString(meta.params[0]);
          _deprecatedTypes.set(clsName, message);
      }
    }

    // Handle metadata for fields.
    var clsFields:Array<FieldDecl> = clsDecl.fields.concat(clsDecl.staticFields).filter((f) -> f.meta.length > 0);
    for (field in clsFields)
    {
      var fieldMeta = field.meta ?? [];
      for (meta in fieldMeta)
      {
        switch (meta.name)
        {
          case ':allow', ':access':
            switch (field.kind)
            {
              case KVar(v):
                // @:access metadata is invalid for class variables.
                if (meta.name == ':access') continue;
              default:
            }
            var listToUse:SafeMap<ClassAccessControl> = meta.name == ':allow' ? allowMetadataControlList : accessMetadataControlList;

            var accessData:ClassAccessControl = listToUse.get(clsName) ?? {cls: null, fields: null};
            var accessControl:AccessControl = parseAccessMetadata(clsDecl, meta);

            if (accessData.fields != null)
            {
              // Append any general packages.
              if (accessControl.pkg != null)
              {
                var fieldAccessData = accessData.fields.get(field.name) ?? {access: null, pkg: null, interfacePackage: null};
                var fieldPkgControl = fieldAccessData.pkg ?? [];

                for (pack in accessControl.pkg)
                {
                  fieldPkgControl.push(pack);
                }
                fieldAccessData.pkg = fieldPkgControl;
                accessData.fields.set(field.name, fieldAccessData);
              }

              // Append the access control to this fields access control data.
              if (accessControl.access != null)
              {
                var fieldAccessData = accessData.fields.get(field.name) ?? {access: null, pkg: null, interfacePackage: null};
                var fieldAccessControl = fieldAccessData.access ?? new Map<String, Array<String>>();
                for (cls => fields in accessControl.access)
                {
                  var fieldsList:Array<String> = fieldAccessControl.get(cls) ?? [];
                  if (fields != null)
                  {
                    for (f in fields)
                    {
                      if (!fieldsList.contains(f))
                        fieldsList.push(f);
                    }
                    fieldAccessControl.set(cls, fieldsList);
                  }
                  else
                  {
                    fieldAccessControl.set(cls, null);
                  }
                  fieldAccessData.access = fieldAccessControl;
                  accessData.fields.set(field.name, fieldAccessData);
                }
              }
            }
            else
            {
              accessData.fields = new Map<String, AccessControl>();
              accessData.fields.set(field.name, accessControl);
            }
            listToUse.set(clsName, accessData);
        case ':deprecation':
          var message:String = Printer.toString(meta.params[0]);
          var fields:Map<String, String> = _deprecatedFields.get(clsName) ?? [];

          fields.set(field.name, message);
          _deprecatedFields.set(clsName, fields);
        }
      }
    }
  }

  public function parseAccessMetadata(clsDecl:ClassDecl, meta:{name:String, params:Array<Expr>}):AccessControl
  {
    var accessControl:AccessControl = {};

    function appendInterface(path:String):Void
    {
      if (accessControl.interfacePackage != null)
        accessControl.interfacePackage.push(path);
      else
        accessControl.interfacePackage = [path];
    }

    function appendPackage(path:String):Void
    {
      if (accessControl.pkg != null)
        accessControl.pkg.push(path)
      else
        accessControl.pkg = [path];
    }

    function appendClass(path:String, ?fields:Null<Array<String>> = null):Void
    {
      if (accessControl.access != null)
      {
        accessControl.access.set(path, fields);
      }
      else
      {
        accessControl.access = new Map<String, Null<Array<String>>>();
        accessControl.access.set(path, fields);
      }
    }

    for (expr in meta.params)
    {
      var classPackageExpr:String = new Printer().exprToString(expr);
      var path:Array<String> = classPackageExpr.split('.');
      if (path.length == 1)
      {
        // We're dealing with an imported class.
        // Classes with no package are auto-imported so this should be fine to check.
        var clsPack:String = clsDecl.imports.get(classPackageExpr)?.fullPath ?? classPackageExpr;
        if (PolymodStaticInterfaceReference.tryBuild(clsPack) != null)
        {
          // We're dealing with an interface package.
          appendInterface(clsPack);
        }
        else
        {
          // Attempt to resolve the class, and if it fails, this access control is for a package.
          var cls:Null<Dynamic> = resolveDottedPath(classPackageExpr);
          if (cls != null)
          {
            appendClass(clsPack);
          }
          else
          {
            appendPackage(clsPack);
          }
        }
      }
      else
      {
        // We're dealing with a multi-dotted package that could potentially also be a field.
        // Class metadata don't have very strict syntax in regular Haxe.

        // Try to see if we can resolve the class first.
        var cls:Null<Dynamic> = resolveDottedPath(classPackageExpr);
        if (cls != null)
        {
          if (cls is PolymodStaticInterfaceReference)
          {
            appendInterface(classPackageExpr);
          }
          else
          {
            appendClass(classPackageExpr);
          }
        }
        else
        {
          var clsField:String = path[path.length - 1];
          var clsPack:String = path.slice(0, -1).join('.');

          // Check for imports just in case the resolved class isn't dotted anymore.
          clsPack = clsDecl.imports.get(clsPack)?.fullPath ?? clsPack;

          cls = resolveDottedPath(clsPack);
          if (cls != null)
          {
            appendClass(clsPack, [clsField]);
          }
          else
          {
            appendPackage(classPackageExpr);
          }
        }
      }
    }
    return accessControl;
  }

  public static function validateImports():Void
  {
    function tryImport(cls:ModuleType, clsImport:ClassImport):Void
    {
      if (PolymodScriptClass.blacklistedScriptClasses.contains(clsImport.fullPath) ||
        (PolymodScriptClass.importOverrides.exists(clsImport.fullPath) && PolymodScriptClass.importOverrides.get(clsImport.fullPath) == null))
      {
        // Set as `null` so it's registered as blacklisted.
        cls.imports.set(clsImport.name, null);
      }
      else
      {
        cls.imports.set(clsImport.name, clsImport);
      }
    }

    // Arrange a list of module types to all validate imports with.
    var scriptedTypes:Array<ModuleType> = [for (cls in _scriptClassDescriptors) cls];
    scriptedTypes = scriptedTypes.concat([for (inter in _scriptInterfaceDescriptors) inter]);
    scriptedTypes = scriptedTypes.concat([for (enm in _scriptEnumDescriptors) enm]);

    for (moduleType in scriptedTypes)
    {
      var fullModulePath:String = Util.getFullyQualifiedName(moduleType);

      // Automatically import module types with the same/parent package.
      for (moduleTypeImport in scriptedTypes)
      {
        if (moduleType == moduleTypeImport) continue;

        var moduleImportFullPath:String = Util.getFullyQualifiedName(moduleTypeImport);

        var moduleImport:ClassImport =
        {
          name: moduleTypeImport.name,
          pkg: moduleTypeImport.pkg,
          fullPath: moduleImportFullPath
        }

        if ((moduleTypeImport.pkg?.length ?? 0) == 0)
        {
          tryImport(moduleType, moduleImport);
          continue;
        }
        else
        {
          var hasPackage:Bool = moduleTypeImport.pkg != null && moduleTypeImport.pkg.length > 0;
          var fullPackage:String = hasPackage ? moduleTypeImport.pkg.join(".") + '.' : '';
          if (hasPackage && fullModulePath.indexOf(fullPackage) == 0)
          {
            tryImport(moduleType, moduleImport);
          }
        }
      }

      // Import native interfaces separately as those are not `ModuleType`
      for (fullInterfacePath in PolymodScriptClass.interfaceImpls.keys())
      {
        var fullPathSplit:Array<String> = fullInterfacePath.split('.');
        var interfaceName:String = fullPathSplit[fullPathSplit.length - 1];
        var interfacePkg:Null<Array<String>> = fullPathSplit.length == 1 ? null : fullPathSplit.slice(0, -1);

        var interfaceImport:ClassImport =
        {
          name: interfaceName,
          pkg: interfacePkg,
          fullPath: fullInterfacePath,
        }

        if ((interfacePkg?.length ?? 0) == 0)
        {
          tryImport(moduleType, interfaceImport);
          continue;
        }

        var hasPackage:Bool = interfacePkg != null && interfacePkg.length > 0;
        if (hasPackage && fullModulePath.indexOf(interfacePkg.join('.') + '.') == 0)
        {
          tryImport(moduleType, interfaceImport);
        }
      }

      // Import classes from the import.hx files.
      var modulePkg:String = moduleType.pkg?.join(".") ?? "";
      for (key => imps in _scriptClassImports)
      {
        if (!modulePkg.startsWith(key) && key.length != 0) continue;

        for (imp in imps)
        {
          if (imp.wildcard)
          {
            for (name => clsImport in importWildcard(moduleType.imports, imp))
            {
              if (!moduleType.imports.exists(name) || moduleType.imports.get(name)?.isDefault)
              {
                tryImport(moduleType, clsImport);
              }
            }
          }
          else if (!moduleType.imports.exists(imp.name) || moduleType.imports.get(imp.name)?.isDefault)
          {
            tryImport(moduleType, imp);
          }
        }
      }

      for (key => uses in _scriptClassUsings)
      {
        if (!modulePkg.startsWith(key) && modulePkg.length != 0) continue;

        for (use in uses)
        {
          if (!moduleType.usings.exists(use.name) || moduleType.usings.get(use.name)?.isDefault)
          {
            moduleType.usings.set(use.name, use);
          }
        }
      }

      // Add the scripted imports.
      for (key => imp in moduleType.importsToValidate)
      {
        if (imp.wildcard)
        {
          for (name => clsImport in importWildcard(moduleType.imports, imp))
          {
            tryImport(moduleType, clsImport);
          }
          continue;
        }

        if (resolveImportedScriptClass(imp))
        {
          tryImport(moduleType, imp);
          continue;
        }

        #if POLYMOD_CPPIA
        // A compiled class has no descriptor, so check the cppia registry too.
        if (PolymodCppiaClassReference.hasCppiaClass(imp.fullPath))
        {
          tryImport(moduleType, imp);
          continue;
        }
        #end

        if (_scriptTypedefs.exists(imp.fullPath)) continue;

        // Attempt to import static fields.
        if ((imp.pkg?.length ?? 0) > 0)
        {
          var path:Array<String> = imp.fullPath.split('.');
          var clsPath:String = imp.pkg.join('.');
          var fldName:String = path[path.length - 1];
          if (_scriptClassDescriptors.exists(clsPath))
          {
            if (PolymodScriptClass.blacklistedScriptClasses.contains(clsPath))
            {
              Polymod.error(
                SCRIPTED_CLASS_BLACKLISTED_MODULE,
                'Could not import static field ${fldName} from scripted class ${clsPath}: scripted class is blacklisted.',
                SCRIPT_RUNTIME
              );
              continue;
            }
            else
            {
              if (PolymodScriptClass.blacklistedScriptClassStaticFields.get(clsPath)?.contains(fldName) ?? false)
              {
                Polymod.error(
                  SCRIPTED_CLASS_BLACKLISTED_MODULE,
                  'Could not import static field ${fldName} from scripted class ${clsPath}: field is blacklisted.',
                  SCRIPT_RUNTIME
                );
                continue;
              }
              else if (PolymodScriptClass.hasScriptClassStaticField(clsPath, fldName))
              {
                imp.field = true;
                moduleType.imports.set(key, imp);
                continue;
              }
              else
              {
                Polymod.error(
                  SCRIPTED_CLASS_UNRESOLVED_IMPORT,
                  'Could not import static field ${fldName}: field does not exist in scripted class ${clsPath}.',
                  SCRIPT_RUNTIME
                );
                continue;
              }
            }
          }
          else if (_scriptEnumDescriptors.exists(clsPath))
          {
            var enm:EnumDecl = _scriptEnumDescriptors.get(clsPath);
            for (fld in enm.fields)
            {
              if (fld.name == fldName)
              {
                imp.field = true;
                moduleType.imports.set(key, imp);
                break;
              }
            }

            if (imp.field) continue;

            Polymod.error(
              SCRIPTED_CLASS_UNRESOLVED_IMPORT,
              'Could not import field ${fldName}: field does not exist in scripted enum ${clsPath}.',
              SCRIPT_RUNTIME
            );
            continue;
          }
        }

        if (_scriptTypedefs.exists(imp.fullPath)) continue;

        Polymod.error(SCRIPTED_CLASS_UNRESOLVED_IMPORT, 'Could not import ${imp.fullPath}. Check to ensure the module exists and is spelled correctly.', SCRIPT_RUNTIME);
      }

      // Add the scripted usings.
      for (key => use in moduleType.usingsToValidate)
      {
        if (_scriptClassDescriptors.exists(use.fullPath))
        {
          moduleType.usings.set(key, use);
          continue;
        }

        Polymod.error(
          SCRIPTED_CLASS_UNRESOLVED_IMPORT,
          'Could not use ${use.fullPath}. Check to ensure the module exists and is spelled correctly.',
          SCRIPT_RUNTIME
        );
      }
    }

    // Clean up invalid class descriptor to prevent further processing
    function removeClass(path:String)
    {
      _scriptClassDescriptors.remove(path);
      registryStamp++;
    }

    // Validate each script class to make sure there's nothing wrong with them.
    for (cls in _scriptClassDescriptors)
    {
      // Check if the scripted classes extend the right type.
      if (cls.extend == null) continue;

      var superClassPath:String = Printer.printType(cls.extend);

      // Templates are ignored completely since there's no type checking in HScript.
      if (superClassPath.indexOf('<') != -1) superClassPath = superClassPath.split('<')[0];

      var fullPath:String = cls.imports.get(superClassPath)?.fullPath ?? superClassPath;

      var clsExtend = PolymodScriptClass.importOverrides.get(fullPath) ?? PolymodScriptClass.classTypedefs.get(fullPath) ?? Type.resolveClass(fullPath);

      #if POLYMOD_CPPIA
      if (PolymodCppiaClassReference.isInactiveCppiaClass(fullPath)) clsExtend = null;
      #end

      #if POLYMOD_WHITE_LIST
      var clsExtendName = clsExtend != null ? Type.getClassName(clsExtend) : '';
      if (#if POLYMOD_CPPIA !PolymodCppiaClassReference.hasCppiaClass(clsExtendName) && #end !PolymodScriptClass.importWhitelist.contains(clsExtendName) && clsExtendName != '')
      {
        Polymod.error(
          SCRIPTED_CLASS_BLACKLISTED_MODULE,
          'Could not extend ${superClassPath}: class is blacklisted.',
          SCRIPT_RUNTIME
        );
        continue;
      }
      #end

      if (PolymodScriptClass.interfaceImpls.exists(fullPath) || _scriptInterfaceDescriptors.exists(fullPath))
      {
        Polymod.error(
          SCRIPTED_CLASS_UNRESOLVED_IMPORT,
          'Class ${cls.name} cannot extend interface ${superClassPath}. Use "implements" instead of "extends".',
          SCRIPT_RUNTIME
        );
        removeClass(fullPath);
        continue;
      }

      if (PolymodScriptClass.importOverrides.exists(fullPath) && PolymodScriptClass.importOverrides.get(fullPath) == null)
      {
        Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Could not extend ${superClassPath}: class is blacklisted.', SCRIPT_RUNTIME);
        removeClass(fullPath);
      }
      else if (PolymodScriptClass.blacklistedScriptClasses.contains(fullPath))
      {
        Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Could not extend ${superClassPath}: scripted class is blacklisted.', SCRIPT_RUNTIME);
        removeClass(fullPath);
      }
      else if (PolymodFinalMacro.getAllClassFinals().contains(fullPath) || _scriptClassDescriptors.get(fullPath)?.isFinal)
      {
        Polymod.error(SCRIPTED_CLASS_UNRESOLVED_IMPORT, 'Cannot extend final class "${superClassPath}".', SCRIPT_RUNTIME);
        removeClass(fullPath);
      }
      else if (clsExtend == null && !_scriptClassDescriptors.exists(fullPath))
      {
        // superClass is not a class or does not exists at all
        Polymod.error(
          SCRIPTED_CLASS_UNRESOLVED_IMPORT,
          'Could not extend ${superClassPath}. Make sure the module to extend ${superClassPath.indexOf('.') != -1 ? "is a valid path" : "has been imported"} and is spelled correctly.',
          SCRIPT_RUNTIME
        );
        removeClass(fullPath);
      }
      else
      {
        if (PolymodScriptClass.backwardsCompatibilityImports.exists(fullPath))
        {
          backwardsCompatibilityImport(fullPath);
        }

        switch (cls.extend)
        {
          case CTPath(_, params):
            cls.extend = CTPath(fullPath.split('.'), params);
          case _:
        }
      }
    }

    // Once all superclasses are resolved, look for circular inheritance and report them.
    var circularExtends:Map<String, String> = [];

    for (path => cls in _scriptClassDescriptors)
    {
      var allPaths:Array<String> = [];
      var currentPath:Null<String> = path;

      while (currentPath != null && !allPaths.contains(currentPath))
      {
        allPaths.push(currentPath);

        var superClassDesc = _scriptClassDescriptors.get(currentPath);
        var superClass:Null<CType> = superClassDesc?.extend;

        if (superClass != null) {
          currentPath = Printer.printType(superClass);
          currentPath = currentPath.split('<')[0]; // Remove type parameters
        } else {
          currentPath = null;
        }
      }

      if (currentPath != null) {
        allPaths.push(currentPath);
        // Record the circular path.
        circularExtends.set(path, allPaths.join('->'));
      }
    }

    for (path => chain in circularExtends)
    {
      // Report invalid circular dependencies and exclude them.
      Polymod.error(SCRIPT_PARSE_FAILED, 'Could not load scripted class "$path", its superclasses form a circular dependency: $chain', SCRIPT_RUNTIME);
      removeClass(path);
    }

    function removeInterface(path:String)
    {
      _scriptInterfaceDescriptors.remove(path);
      registryStamp++;
    }

    // Re-iterate through the interfaces to validate that any extends are properly imported.
    // We don't have an Interp inside interfaces so we have to do this.
    for (path => inter in _scriptInterfaceDescriptors)
    {
      if (inter.extend.length == 0) continue;

      var interfacePath:String = path;

      for (extend in inter.extend)
      {
        var superClassPath:String = Printer.printType(extend);

        // Ignore templates.
        if (superClassPath.indexOf('<') != -1) superClassPath = superClassPath.split('<')[0];

        switch (extend)
        {
          case CTPath(path, _):
            var fullPath = inter.imports.get(superClassPath)?.fullPath ?? superClassPath;

            // Check to see if said interface exists.
            if (!PolymodScriptClass.interfaceImpls.exists(fullPath) && !_scriptInterfaceDescriptors.exists(fullPath))
            {
              Polymod.error(
                SCRIPTED_CLASS_UNRESOLVED_IMPORT,
                'Cannot extend Interface "${superClassPath}" Check to ensure it exists and is spelled correctly.',
                SCRIPT_RUNTIME
              );
              removeInterface(interfacePath);
              break;
            }
            else if (PolymodFinalMacro.getAllInterfacesFinals().contains(fullPath) || _scriptInterfaceDescriptors.get(fullPath)?.isFinal)
            {
              Polymod.error(SCRIPTED_CLASS_UNRESOLVED_IMPORT, 'Cannot extend final interface "${superClassPath}".', SCRIPT_RUNTIME);
              removeInterface(interfacePath);
              break;
            }
          default:
        }
      }
    }
    PolymodStaticInterfaceReference.cacheScriptedInterfaces();
  }

  static function importWildcard(importList:Map<String, ClassImport>, wildcardImport:ClassImport):Map<String, ClassImport>
  {
    var pack:String = wildcardImport.fullPath;
    var classesToImport:Array<String> = [];

    if (PolymodScriptClass.baseClassesByPackage.exists(pack) && pack != 'polymod' && !pack.startsWith('polymod.'))
      classesToImport = classesToImport.concat(PolymodScriptClass.baseClassesByPackage.get(pack));

    if (PolymodScriptClass.scriptClassesByPackage.exists(pack))
      classesToImport = classesToImport.concat(PolymodScriptClass.scriptClassesByPackage.get(pack));

    var validImports:Map<String, ClassImport> = [];

    if (classesToImport.length == 0)
    {
      // No classes found in package, we assume this is a fields import
      var classImport:ClassImport = {
        name: "",
        pkg: pack.split('.'),
        fullPath: pack,
        field: false
      };

      if (resolveImportedClass(classImport, false, true) && classImport.cls == null && classImport.enm == null && classImport.abs == null)
      {
        // We weren't able to resolve any native class, so we check for scripted classes.
        if (_scriptClassDescriptors.exists(classImport.fullPath))
        {
          if (PolymodScriptClass.blacklistedScriptClasses.contains(classImport.fullPath))
          {
            Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Could not import static fields: Scripted class "${classImport.fullPath}" is blacklisted.', SCRIPT_RUNTIME);
            return [];
          }

          var cls:ClassDecl = _scriptClassDescriptors.get(classImport.fullPath);
          for (fld in cls.staticFields)
          {
            // Don't import this field if it has the `@:noImportGlobal` metadata.
            if (fld.meta.findIndex((m) -> m.name == ':noImportGlobal') != -1)
              continue;

            // Check to make sure this isn't a blacklisted field.
            if (PolymodScriptClass.blacklistedScriptClassStaticFields.get(classImport.fullPath)?.contains(fld.name) ?? false)
            {
              Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT,
                'Scripted enum field "${fld.name}" has already been imported.\nThis import from "${classImport.pkg.join('.')}" will now overwrite it!', SCRIPT_RUNTIME);
              continue;
            }

            var fieldImport:ClassImport =
            {
              name: fld.name,
              pkg: classImport.pkg,
              fullPath: '${classImport.fullPath}.${fld.name}',
              field: true
            }

            if (importList.exists(fld.name))
            {
              Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT,
                'Scripted enum field "${fld.name}" has already been imported.\nThis import from "${classImport.pkg.join('.')}" will now overwrite it!', SCRIPT_RUNTIME);
            }
            validImports.set(fld.name, fieldImport);
          }
        }
        else if (_scriptEnumDescriptors.exists(classImport.fullPath))
        {
          var enm:EnumDecl = _scriptEnumDescriptors.get(classImport.fullPath);
          for (fld in enm.fields)
          {
            var fieldImport:ClassImport =
            {
              name: fld.name,
              pkg: classImport.pkg,
              fullPath: '${classImport.fullPath}.${fld.name}',
              field: true
            };

            if (importList.exists(fld.name))
            {
              Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT,
                'Scripted enum field "${fld.name}" has already been imported.\nThis import from "${classImport.pkg.join('.')}" will now overwrite it!', SCRIPT_RUNTIME);
            }
            validImports.set(fld.name, fieldImport);
          }
        }
        else
        {
          Polymod.error(SCRIPTED_CLASS_UNRESOLVED_IMPORT, 'Could not find any classes or fields to import in "${pack}".', SCRIPT_RUNTIME);
          return [];
        }
      }
      else
      {
        // Retrieve the static fields to import from native classes.
        var fields:Array<String> = [];

        var ref:Null<Dynamic> = classImport.cls;
        if (ref == null) ref = classImport.enm;
        if (ref == null) ref = classImport.abs?.absImpl;
        if (ref != null)
        {
          fields = ref is Enum ? Type.getEnumConstructs(ref) : PolymodAbstractScriptClass.retrieveClassFields(ref);

          var classOverrides = PolymodScriptClass.staticFieldOverrides.get(ref);

          for (fieldName in fields)
          {
            var fieldOverride = classOverrides != null ? classOverrides.get(fieldName) : null;
            var resolvedName:String = (fieldOverride != null && fieldOverride.aliasName != null) ? fieldOverride.aliasName : fieldName;
            var resolvedCls:Null<Class<Dynamic>> = (fieldOverride != null && fieldOverride.aliasClass != null) ? fieldOverride.aliasClass : classImport.cls;
            var targetRef:Dynamic = (fieldOverride != null && fieldOverride.aliasClass != null) ? fieldOverride.aliasClass : ref;

            if ((PolymodScriptClass.blacklistedStaticFields.get(targetRef)?.contains(resolvedName) ?? false))
            {
              continue;
            }

            var fieldImport:ClassImport = {
              name: resolvedName,
              pkg: classImport.pkg,
              fullPath: '${classImport.fullPath}.${resolvedName}',
              cls: resolvedCls,
              enm: classImport.enm,
              abs: classImport.abs,
              field: true,
            };

            if (importList.exists(resolvedName))
            {
              Polymod.warning(
                SCRIPTED_CLASS_REDUNDANT_IMPORT,
                '${ref is Enum ? 'Enum' : 'Class'} field "${resolvedName}" has already been imported.\nThis import from "${classImport.pkg.join('.')}" will now overwrite it!',
                SCRIPT_RUNTIME
              );
            }
            validImports.set(resolvedName, fieldImport);
          }
        }
        else
        {
          Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Could not import static fields: "${classImport.fullPath}" is blacklisted.', SCRIPT_RUNTIME);
        }
      }
    }
    else
    {
      for (clsName in classesToImport)
      {
        if (clsName.endsWith('_Impl_')) continue; // Exclude implementation classes.

        var name:String = clsName.substr(pack.length + 1);
        if (importList.exists(name))
        {
          if (importList.get(name) == null)
          {
            Polymod.error(SCRIPTED_CLASS_BLACKLISTED_MODULE, 'Scripted class ${name} is blacklisted and cannot be used in scripts.', SCRIPT_RUNTIME);
          }
          else
          {
            Polymod.warning(SCRIPTED_CLASS_REDUNDANT_IMPORT, 'Scripted class ${name} has already been imported.', SCRIPT_RUNTIME);
          }
          continue;
        }

        var classImport:ClassImport =
        {
          name: name,
          pkg: pack.split('.'),
          fullPath: clsName,
          cls: null,
          abs: null,
          enm: null,
        }

        if (resolveImportedClass(classImport) && classImport.cls == null && classImport.enm == null && classImport.abs == null)
        {
          // Check if this is a scripted class.
          if (resolveImportedScriptClass(classImport))
          {
            validImports.set(classImport.name, classImport);
            continue;
          }
        }
        validImports.set(classImport.name, classImport);
      }
    }
    return validImports;
  }

  /**
   * Warns the user that the given import of `path` is used for backwards compatibility.
   * @param path The path to alert the user of.
   */
  public static function backwardsCompatibilityImport(path:String):Void
  {
    // Don't throw a warning if this is already a default import.
    if (PolymodScriptClass.defaultImports.exists(path))
      return;

    // This import alias is a backwards compatibility import, notify the user that they should change the class to the provided one.
    var backwardsCompatInfo = PolymodScriptClass.backwardsCompatibilityImports.get(path);
    if (backwardsCompatInfo != null)
    {
      var newClassName:String = Type.getClassName(backwardsCompatInfo.cls);
      var infoMessage:String = backwardsCompatInfo.info.message ?? 'Please import and adjust your script to use $newClassName instead.';
      var message:String = 'Scripted class ${path} has been changed since ${backwardsCompatInfo.info.version}.\nWhile this import can be used, read the below to help with migration:\n$infoMessage';

      Polymod.warning(SCRIPTED_CLASS_BACKWARDS_COMPATIBILITY_IMPORT, message, SCRIPT_RUNTIME);
    }
  }

  /**
   * Checks to see if the given class is deprecated and warns the user if so.
   * @param cls The class to check. If this is deprecated as well it'll thrown an error.
   */
  public function checkTypeForDeprecation(cls:Null<String>):Void
  {
    if (cls == null || !_deprecatedTypes.exists(cls) || _cachedDeprecatedTypes.contains(cls))
      return;

    var message:String = _deprecatedTypes.get(cls);

    Polymod.warning(SCRIPTED_CLASS_FIELD_DEPRECATED, 'Type $cls is deprecated\n$message', SCRIPT_RUNTIME);

    _cachedDeprecatedTypes.push(cls);
  }

  /**
   * Checks to see if the given class is deprecated and warns the user if so.
   * @param cls The class to check. If this is deprecated as well it'll thrown an error.
   * @param f The field to check.
   */
  public function checkFieldForDeprecation(cls:Null<String>, f:String):Void
  {
    if (cls == null || !_deprecatedFields.get(cls)?.exists(f) ?? false)
      return;

    // If we've already warned the user the field has been deprecated, don't warn them again.
    if (_cachedDeprecatedFields.get(cls).contains(f))
      return;

    var message:String = _deprecatedFields.get(cls).get(f);

    Polymod.warning(SCRIPTED_CLASS_FIELD_DEPRECATED, 'Field $f is deprecated\n$message', SCRIPT_RUNTIME);

    var fields = _cachedDeprecatedFields.get(cls) ?? [];
    fields.push(f);

    _cachedDeprecatedFields.set(cls, fields);
  }

  /**
   * Validates the minimum argument requirement by using the rightmost required argument index
   * and ensures the param count is matching the actual length of the given arguments.
   * Throws an error if validation fails.
   *
   * @param param The function parameters
   * @param args The given arguments
   * @param name The function name
   */
  public function validateArgumentCount(params:Array<Argument>, args:Array<Dynamic>, name:Null<String>):Void
  {
    // getters/setters have null given arguments it seems, so we return early
    if (args == null) return;

    var minParams = 0;
    //    var maxAllowed = params.length;

    for (i in 0...params.length)
    {
      var p = params[i];
      if (!p.opt && p.value == null) minParams = i + 1;
    }

    final funcName:String = (name != null) ? " for function '" + name + "'" : "";
    if (args.length < minParams)
    {
      error(EInvalidArgCount(funcName, minParams, args.length));
    }
    //    else if (args.length > maxAllowed)
    //    {
    //      // Manual return for `new` as parameter count shouldn't matter here
    //      if (name == "new") return;
    //      error(EExceedArgsCount(funcName, maxAllowed, args.length));
    //    }
  }

  function validateAssignment(expr:Null<Expr>)
  {
    if (expr == null) return;

    switch (Tools.expr(expr))
    {
      case EWhile(_) | EDoWhile(_) | EFor(_) | EForGen(_) | EThrow(_) | EReturn(_) | EBreak | EContinue:
        error(ECustom("Cannot assign an expression that does not return a value."));
      default:
    }
  }

  function buildBindArgs(args:Array<Dynamic>, bindArgs:Array<Dynamic>):Array<Dynamic>
  {
    if ((args.findIndex((arg) -> arg == '_') == -1) || args.length == 0)
      return args;

    var funcArgs:Array<Dynamic> = args.copy();
    for (i in 0...funcArgs.length)
    {
      if (funcArgs[i] == '_')
      {
        if (bindArgs.length > 0)
          funcArgs[i] = bindArgs.shift();
      }
    }
    return funcArgs;
  }

  function handleCatch(error:Dynamic, catches:Array<{name:String, t:Null<CType>, e:Expr}>, oldDeclared:Int, oldTry:Bool):Dynamic
  {
    var err = error;
    if (error is Expr.Error)
    {
      #if hscriptPos
      err = error.e;
      #end
    }

    try
    {
      var catchExpr = catches.shift();
      var n:String = catchExpr.name;

      // restore vars
      restore(oldDeclared);

      inTry = oldTry;
      // declare 'v'
      declared.push({
        n: n,
        old: locals.get(n)
      });

      var caught:Dynamic = err;
      if (error is Expr.Error)
      {
        caught = switch (cast (err : EnumValue))
        {
          case EScriptThrow(errValue): errValue;
          default: error;
        }
      }

      locals.set(n, {
        r: catchExpr.t == null ? @:privateAccess haxe.Exception.caught(caught) : caught
      });
      var v:Dynamic = expr(catchExpr.e);
      restore(oldDeclared);
      return v;
    }
    catch (e:Stop)
    {
      inTry = oldTry;
      throw e;
    }
    catch (e:Dynamic)
    {
      // We recursively call the function again so multiple catch functions can be called.
      if (catches.length > 0)
      {
        return handleCatch(e, catches, oldDeclared, oldTry);
      }
      else
      {
        // Throw the original error.
        inTry = oldTry;
        throw e;
      }
    }
  }

  private inline function buildScriptClassStaticFunction(clsName:String, fieldName:String):Dynamic
  {
    return Reflect.makeVarArgs(function(args:Array<Dynamic>):Dynamic
    {
      return callScriptClassStaticFunction(clsName, fieldName, args);
    });
  }

  public function hasScriptClassStaticField(clsName:String, fieldName:String):Bool
  {
    // Every scripted class has these functions, so we force the check to return true.
    if (['scriptInit', 'listScriptClasses'].contains(fieldName)) return true;

    #if POLYMOD_CPPIA
    if (!_scriptClassDescriptors.exists(clsName) && PolymodCppiaClassReference.hasCppiaClass(clsName))
    {
      return getScriptClassStaticFields(clsName).contains(fieldName);
    }
    #end

    return getScriptClassStaticFieldDecl(clsName, fieldName) != null;
  }

  public function hasScriptClassStaticFunction(clsName:String, fnName:String):Bool
  {
    // Every scripted class has these functions, so we force the check to return true.
    if (["scriptInit", "listScriptClasses"].contains(fnName)) return true;

    #if POLYMOD_CPPIA
    if (!_scriptClassDescriptors.exists(clsName) && PolymodCppiaClassReference.hasCppiaClass(clsName))
    {
      var cppiaCls = PolymodCppiaClassReference.getCppiaClass(clsName);
      return cppiaCls != null && getScriptClassStaticFields(clsName).contains(fnName) && Reflect.isFunction(Reflect.field(cppiaCls, fnName));
    }
    #end

    if (hasScriptClassStaticField(clsName, fnName))
    {
      switch (getScriptClassStaticFieldDecl(clsName, fnName).kind)
      {
        case KFunction(_func):
          return true;
        case _:
      }
    }

    return false;
  }

  public function getScriptClassStaticFields(clsName:String):Array<String>
  {
    if (_staticFieldsListCache.exists(clsName))
    {
      return _staticFieldsListCache.get(clsName);
    }

    #if POLYMOD_CPPIA
    if (!_scriptClassDescriptors.exists(clsName) && PolymodCppiaClassReference.hasCppiaClass(clsName))
    {
      var cppiaCls = PolymodCppiaClassReference.getCppiaClass(clsName);
      var cppiaFields:Array<String> = cppiaCls != null ? PolymodAbstractScriptClass.retrieveClassFields(cppiaCls) : [];
      _staticFieldsListCache.set(clsName, cppiaFields);
      return cppiaFields;
    }
    #end

    var cls:Null<ClassDecl> = _scriptClassDescriptors.get(clsName);
    if (cls == null)
    {
      Polymod.error(SCRIPTED_CLASS_NOT_REGISTERED, 'Scripted class $clsName has not been defined.', SCRIPT_RUNTIME);
      return [];
    }

    var fields:Array<String> = ["scriptInit", "listScriptClasses"];
    for (f in cls.staticFields)
    {
      if (!fields.contains(f.name))
      {
        fields.push(f.name);
      }
    }

    _staticFieldsListCache.set(clsName, fields);
    return fields;
  }

  public function getScriptClassStaticField(clsName:String, fieldName:String, bypassAccessor:Bool = false):Null<Dynamic>
  {
    #if POLYMOD_CPPIA
    if (!_scriptClassDescriptors.exists(clsName))
    {
      var cppia = PolymodCppiaClassReference.tryBuildCppia(clsName);
      if (cppia != null) return cppia.getField(fieldName);
    }
    #end

    var prefixedName = clsName + '#' + fieldName;
    var fieldDecl = getScriptClassStaticFieldDecl(clsName, fieldName);

    if (fieldDecl != null)
    {
      switch (fieldDecl.kind)
      {
        case KFunction(fn):
          if (!this.variables.exists(prefixedName))
          {
            var result = buildScriptClassStaticFunction(clsName, fieldName);
            this.variables.set(prefixedName, result);
            return result;
          }
          return this.variables.get(prefixedName);

        case KVar(v):
          if (v.get != null)
          {
            switch (v.get)
            {
              case 'get':
                if (!bypassAccessor)
                {
                  var getterFunc = 'get_${fieldName}';
                  final getName = '${clsName}#$getterFunc';
                  if (hasScriptClassStaticFunction(clsName, getterFunc))
                  {
                    if (_propTrack.exists(getName))
                    {
                      // Fallback like a normal variable.
                    }
                    else
                    {
                      _propTrack.set(getName, true);
                      var result = callScriptClassStaticFunction(clsName, getterFunc, []);
                      _propTrack.remove(getName);
                      return result;
                    }
                  }
                  else
                  {
                    throw 'Could not resolve getter for property ${prefixedName}';
                  }
                }

              case 'default':
                // Fallback like a normal variable.

              default:
                throw 'Could not resolve getter for property ${prefixedName}';
            }
          }

          if (this.variables.exists(prefixedName))
          {
            return this.variables.get(prefixedName);
          }
          else if (v.expr != null)
          {
            var result = this.exprWithType(v.expr, v.type);
            this.variables.set(prefixedName, result);
            return result;
          }
          else
          {
            throw 'Could not resolve field declaration for ${prefixedName}';
          }

        default:
          throw 'Could not resolve field kind for ${prefixedName}';
      }
    }
    else
    {
      error(EInvalidAccess(fieldName));
      return null;
    }
  }

  public function setScriptClassStaticField(clsName:String, fieldName:String, value:Dynamic, bypassAccessor:Bool = false):Null<Dynamic>
  {
    var prefixedName = clsName + '#' + fieldName;
    var fieldDecl = getScriptClassStaticFieldDecl(clsName, fieldName);
    if (fieldDecl != null)
    {
      switch (fieldDecl.kind)
      {
        case KFunction(fn):
          if (fn.isdynamic)
          {
            if (Reflect.isFunction(value))
            {
              this.functions.set(prefixedName, value);
              return value;
            }
            else
            {
              throw 'Cannot assign non-function value to dynamic function "${fieldName}"';
            }
          }
          else
          {
            throw 'Cannot override non-dynamic function "${fieldName}"';
          }
        case KVar(v):
          if (v.isfinal)
          {
            throw 'Cannot override final static field ${prefixedName}';
          }
          if (v.set != null)
          {
            switch (v.set)
            {
              case 'set':
                if (!bypassAccessor)
                {
                  var setterFunc = 'set_${fieldName}';
                  final setName = '${clsName}#$setterFunc';
                  if (hasScriptClassStaticFunction(clsName, setterFunc))
                  {
                    if (!_propTrack.exists(setName))
                    {
                      _propTrack.set(setName, true);
                      var out = callScriptClassStaticFunction(clsName, setterFunc, [value]);
                      _propTrack.remove(setName);
                      return (out == null) ? value : out;
                    }
                    else
                    {
                      this.variables.set(prefixedName, value);
                      return value;
                    }
                  }
                  else
                  {
                    throw 'Could not resolve setter for property ${prefixedName}';
                  }
                }
                else
                {
                  this.variables.set(prefixedName, value);
                  return value;
                }

              case 'never':
                throw 'Cannot assign to property ${prefixedName}';

              case 'null':
                throw 'Cannot assign to property ${prefixedName}';

              case 'default':
                this.variables.set(prefixedName, value);
                return value;
              default:
                throw 'Could not resolve setter for property ${prefixedName}';
            }
          }
          else
          {
            this.variables.set(prefixedName, value);
            return value;
          }
      }
    }
    else
    {
      error(EInvalidAccess(fieldName));
      return null;
    }
  }

  /**
   * Retrieve a static field declaration of a scripted class.
   * @param clsName The full classpath of the scripted class.
   * @param fieldName The name of the field to retrieve.
   * @return The value of the field.
   */
  public function getScriptClassStaticFieldDecl(clsName:String, fieldName:String):Null<FieldDecl>
  {
    var cacheKey = clsName + "." + fieldName;

    // Check if it's already in the cache.
    if (_staticFieldDeclCache.exists(cacheKey))
    {
      return _staticFieldDeclCache.get(cacheKey);
    }

    if (_scriptClassDescriptors.exists(clsName))
    {
      var cls = _scriptClassDescriptors.get(clsName);
      var staticFields = cls.staticFields;

      for (f in staticFields)
      {
        if (f.name == fieldName)
        {
          _staticFieldDeclCache.set(cacheKey, f);
          return f;
        }
      }

      // Fallthrough: Cache the null result to avoid repeated lookups for missing fields
      _staticFieldDeclCache.set(cacheKey, null);
      return null;
    }
    else
    {
      Polymod.error(SCRIPTED_CLASS_NOT_REGISTERED, 'Scripted class $clsName has not been defined.', SCRIPT_RUNTIME);
      return null;
    }
  }
}

typedef LocalVar =
{
  var r:Dynamic;
  var ?isfinal:Bool;
  var ?isstatic:Bool;
}
private class ArrayIterator<T>
{
  var a:Array<T>;
  var pos:Int;

  public inline function new(a)
  {
    this.a = a;
    this.pos = 0;
  }

  public inline function hasNext()
  {
    return pos < a.length;
  }

  public inline function next()
  {
    return a[pos++];
  }
}
