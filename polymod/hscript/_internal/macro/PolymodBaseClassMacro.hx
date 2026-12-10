package polymod.hscript._internal.macro;

#if macro
import haxe.macro.Compiler;
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import Type as HaxeType;

using haxe.macro.Tools;
using StringTools;

/**
 * `PolymodBaseClassMacro` is responsible for adding fields to all classes to make them extendable.
 * Additionally, it makes the base functions named differently and creates new functions in their stead
 * to make them first pass through abstract script class, if it exists.
 */
@:access(haxe.macro.TypeTools)
class PolymodBaseClassMacro
{
  /**
   * A metadata that's added to the classes that have been run through this macro.
   * This tells the function that they shouldn't be checked again.
   */
  public static final PROCESS_FINISHED_META:String = ':hscriptBaseCreated';

  /**
   * A metadata a compiled script puts on one of its own classes to have these fields built for it.
   * That is what lets an hscript class extend a class a compiled script declares.
   */
  public static final CPPIA_EXTENDABLE_META:String = ':hscriptExtendable';

  /**
   * A metadata added to the root classes which received the `_asc` field.
   * This lets subclasses check for the field without retrieving the fields of their superclasses.
   */
  public static final ASC_ROOT_META:String = ':hscriptAscRoot';

  /**
   * A list of package name prefixes for which this macro should not be executed.
   */
  public static final PACKAGE_FILTERS:Array<String> = ['polymod.', 'hl.'];

  static function useBridge():Bool
  {
    return Context.defined('cppia');
  }

  /**
   * Override Reflect's functions to point towards the abstract script class.
   */
  public static function buildReflect():Array<Field>
  {
    var localClass:Null<Ref<ClassType>> = Context.getLocalClass();
    if (localClass == null) return null;

    var cls:ClassType = localClass.get();
    var pos:Position = Context.currentPos();
    var fields:Array<Field> = Context.getBuildFields();

    // Override functions based
    for (fld in fields)
    {
      switch (fld.kind)
      {
        case FFun(f):
          if (f.expr == null) continue;

          overrideReflectField(fld, f);

        default:
          // Do nothing.
      }
    }

    return fields;
  }

  static function overrideReflectField(fld:Field, f:Function):Void
  {
    switch (fld.name)
    {
      case 'hasField':
        fld.access?.remove(AInline);
        f.expr = macro @:pos(f.expr.pos)
          {
            if (o == null) return false;

            var ascChecks:Array<Dynamic> = [o, o._asc];
            for (asc in ascChecks)
            {
              if (asc == null || !Std.isOfType(asc, polymod.hscript._internal.types.PolymodScriptClass)) continue;
              if (polymod.hscript.PolymodScriptBridge.fieldExists(asc, field, true)) return true;
            }

            ${f.expr}
          };

      case 'field' | 'getProperty':
        fld.access?.remove(AInline);
        f.expr = macro @:pos(f.expr.pos)
          {
            if (o == null) return null;

            var ascChecks:Array<Dynamic> = [o, o._asc];
            var skipAscFrom:Null<Array<String>> = o._skipAscFrom;
            if (skipAscFrom == null || !skipAscFrom.contains(field))
            {
              for (asc in ascChecks)
              {
                if (asc == null || !Std.isOfType(asc, polymod.hscript._internal.types.PolymodScriptClass)) continue;
                if (polymod.hscript.PolymodScriptBridge.fieldExists(asc, field, true))
                {
                  asc.inBypassAccessor = ($v{fld.name} == 'field');
                  return polymod.hscript.PolymodScriptBridge.fieldRead(asc, field, true);
                }
              }
            }

            ${f.expr}
          };

      case 'setField' | 'setProperty':
        fld.access?.remove(AInline);
        f.expr = macro @:pos(f.expr.pos)
          {
            if (o == null) return;

            var ascChecks:Array<Dynamic> = [o, o._asc];
            var skipAscFrom:Null<Array<String>> = o._skipAscFrom;
            if (skipAscFrom == null || !skipAscFrom.contains(field))
            {
              for (asc in ascChecks)
              {
                if (asc == null || !Std.isOfType(asc, polymod.hscript._internal.types.PolymodScriptClass)) continue;
                if (polymod.hscript.PolymodScriptBridge.fieldExists(asc, field, true))
                {
                  asc.inBypassAccessor = ($v{fld.name} == 'setField');
                  polymod.hscript.PolymodScriptBridge.fieldWrite(asc, field, value, true);
                  return;
                }
              }
            }

            ${f.expr}
          };
    }
  }

  public static function buildBaseClass():Array<Field>
  {
    var localClass:Null<Ref<ClassType>> = Context.getLocalClass();

    // Building wasn't called from a class; skip.
    if (localClass == null) return null;

    var cls:ClassType = localClass.get();
    var pos:Position = Context.currentPos();

    // Make sure the macro doesn't run twice on the class.
    if (cls.meta.has(PROCESS_FINISHED_META)) return null;
    cls.meta.add(PROCESS_FINISHED_META, [], pos);

    // Omit being able to extend some classes.
    if (cls.isInterface || cls.isAbstract || cls.isExtern || cls.isFinal) return buildPatchOnly(cls);

    // Exclude classes that start with an underscore, as they indicate classes that were created through compilation from parameters.
    if (cls.name.startsWith('_') || (cls.pack.length > 0 && cls.pack[cls.pack.length - 1].startsWith('_'))) return buildPatchOnly(cls);

    // Disallow generic classes, as they mess with this macro.
    if (!HaxeType.enumEq(cls.kind, KNormal)) return buildPatchOnly(cls);

    // If a class has type parameters but without any constraints (default values), it wouldn't be possible to extend them on runtime.
    for (param in cls.params)
    {
      switch (param.t)
      {
        case TInst(_.get() => classType, params):
          switch (classType.kind)
          {
            case KTypeParameter(c) if (c.length == 0):
              return buildPatchOnly(cls);
            default:
          }
        default:
      }
    }

    // Core api classes require type which can't be specified on runtime.
    if (cls.meta.has(':coreApi')) return buildPatchOnly(cls);

    // Classes specified to act as anonymous structures shouldn't be extended.
    if (cls.meta.has(':structInit')) return buildPatchOnly(cls);

    // :nativeGen makes the class get treated as an extern, so it shouldn't be extended.
    if (cls.meta.has(':nativeGen')) return buildPatchOnly(cls);

    // :unreflective disallows runtime reflection within the class, making it useless to extend.
    if (cls.meta.has(':unreflective')) return buildPatchOnly(cls);

    var fullClsName:String = formatClassString(cls);
    // Disallow extending certain classes.
    for (filter in PACKAGE_FILTERS)
    {
      if (fullClsName.indexOf(filter) == 0) return buildPatchOnly(cls);
    }

    if (Context.defined('cppia') && !isHostClass(fullClsName) && !cls.meta.has(CPPIA_EXTENDABLE_META)) return buildPatchOnly(cls);

    // Fields are only retrieved once the class is known to be extendable.
    // Skipped classes return `null` (no changes), which is much cheaper than resubmitting their unchanged fields.
    var fields:Array<Field> = Context.getBuildFields();

    // Patch hooks go in before the hscript fields are added, so those are never patched.
    var patched:Bool = polymod.patch.PatchMacro.wantsClass(cls);
    if (patched) polymod.patch.PatchMacro.apply(cls, fields);

    // Check if a class already has one of the fields needed for the scripts before attempting to build fields.
    // We only need to check (and add) instance fields if a class doesn't extend anything, considering extending classes inherit them.
    var neededStaticFields:Array<String> = [
      'scriptInit',
      'listScriptClasses',
      'scriptStaticCall',
      'scriptStaticGet',
      'scriptStaticSet',
      'scriptStaticHas',
      'scriptStaticHasFunc',
      '_isHScriptedClass'
    ];
    var neededInstFields:Array<String> = [
      '_asc',
      '_skipAscFrom',
      'scriptCallSuper',
      'scriptCall',
      'scriptGet',
      'scriptSet',
      'scriptHas',
      'getScriptClassName'
    ];

    for (fld in fields)
    {
      if (fld.name == 'new' && fld.access?.contains(AInline) ?? false) return patched ? fields : null;

      if (fld.access.contains(AStatic) && neededStaticFields.contains(fld.name))
      {
        Context.info(
          'PolymodBaseClassMacro: Couldn\'t build hscript fields for the class $fullClsName since it already has the static field ${fld.name}.',
          pos
        );
        return patched ? fields : null;
      }
      else if (cls.superClass == null && neededInstFields.contains(fld.name))
      {
        Context.info(
          'PolymodBaseClassMacro: Couldn\'t build hscript fields for the class $fullClsName since it already has the instance field ${fld.name}.',
          pos
        );
        return patched ? fields : null;
      }
    }

    // Build the hscript needed fields.
    fields = fields.concat(buildBaseClassInstanceFields(cls));
    fields = fields.concat(buildBaseClassStaticFields(cls));
    if (cls.superClass == null) cls.meta.add(ASC_ROOT_META, [], pos);

    // Override the functions now since the `_asc` field was generated.
    overrideBaseFunctions(cls, fields, neededInstFields);

    return fields;
  }

  /**
   * Builds only the patches for the class, if it is a patched class.
   */
  static function buildPatchOnly(cls:ClassType):Null<Array<Field>>
  {
    if (!polymod.patch.PatchMacro.wantsClass(cls)) return null;

    var fields:Array<Field> = Context.getBuildFields();
    polymod.patch.PatchMacro.apply(cls, fields);
    return fields;
  }

  /**
   * Overrides the provided functions of the class to point directly to `_asc`.
   * Overriding functions works by overriding the base function to first point to the script class and its subclasses if the function shouldn't be skipped.
   * @param cls     The class whose fields to use to check for things such as if they already have the `_asc` field.
   * @param fields  The fields to override.
   * @param exclude Which functions to exclude from being overriden.
   */
  static function overrideBaseFunctions(cls:ClassType, fields:Array<Field>, ?exclude:Array<String>):Void
  {
    // Skip overriding functions during `display` mode. This avoids issues with code completion.
    // We cannot check using an #if conditional because those are evaluated at parse time.
    if (Context.defined('display')) return;

    // Don't override anything if the class (or the superclass) doesn't have the _asc field.
    if (!hasAscField(cls)) return;

    for (i in 0...fields.length)
    {
      // Exclude fields specified in the array.
      if (exclude != null && exclude.contains(fields[i].name)) continue;

      // Skip overriding functions which are Generics.
      // This is because this actually creates several different functions at compile time.
      // TODO: Can we somehow override these functions?
      if ([for (m in fields[i].meta ?? []) m.name].contains(':generic')) continue;

      // Skip overriding @:unreflective functions.
      if ([for (m in fields[i].meta ?? []) m.name].contains(':unreflective')) continue;

      // We need to skip overriding functions which are inline.
      // Normal Haxe classes can't override these functions anyway, so we can skip them.
      if (fields[i].access.contains(AInline)) continue;

      // Macro functions cannot be overriden on runtime so they should be excluded.
      if (fields[i].access.contains(AMacro)) continue;

      // Don't override static functions since `_asc` is an instance field.
      if (fields[i].access.contains(AStatic)) continue;

      // Don't override constructors since script classes are instantiated differently anyways.
      if (fields[i].name == 'new') continue;

      // Don't override functions which are already generated by this macro.
      if (fields[i].name.startsWith(polymod.patch.PatchMacro.ORIG_PREFIX)) continue;

      switch (fields[i].kind)
      {
        case FFun(f):
          if (f.expr == null) continue;

          var argExprs:Array<Expr> = [for (arg in f.args) macro $i{arg.name}];

          // Sometimes a function can have dectorators to indicate the return type, but for other cases we need to check
          // if the function itself returns something by looking at the expression itself.
          var doesReturnVoid:Bool = true;
          if (f.ret == null)
          {
            function findValidReturn(expr:Expr):Null<Expr>
            {
              return switch (expr?.expr)
              {
                case EReturn(e) if (e != null):
                  expr;
                case EIf(_, e1, e2):
                  findValidReturn(e1) ?? findValidReturn(e2); // It's possible for a function to end with `if/else`, each with a return.
                case EMeta(_, e):
                  findValidReturn(e);
                case EBlock(exprs) if (exprs?.length > 0):
                  exprs.filter((e) -> findValidReturn(e) != null)[0];
                case ESwitch(_, cases, ret):
                  findValidReturn(ret) ?? cases.filter((c) -> findValidReturn(c?.expr) != null)[0]?.expr;
                case ETry(expr, catches):
                  findValidReturn(expr) ?? catches.filter((c) -> findValidReturn(c?.expr) != null)[0]?.expr;
                case EFor(_, expr):
                  findValidReturn(expr);
                case EWhile(_, e, _):
                  findValidReturn(e);
                default:
                  null;
              }
            }

            doesReturnVoid = (findValidReturn(f.expr) == null);
          }
          else
          {
            doesReturnVoid = (f.ret.toString() == 'Void');
          }

          var callExpr:Expr = macro polymod.hscript.PolymodScriptBridge.callOn(scriptCls, $v{fields[i].name}, [$a{argExprs}]);
          var scriptCallExpr:Expr = doesReturnVoid ? callExpr : (macro return cast $callExpr);
          scriptCallExpr.pos = f.expr.pos;

          // This is generated for every function of every class, so keep it small; the script lookup happens in the bridge.
          // The original body goes in an `else` branch with no `return` inside a loop, so the function can still be inlined at call sites.
          f.expr = macro @:pos(f.expr.pos)
            {
              var scriptCls:Dynamic = (_asc == null) ? null : polymod.hscript.PolymodScriptBridge.findOverride(_asc, _skipAscFrom, $v{fields[i].name});
              if (scriptCls != null) $scriptCallExpr
              else
                ${f.expr}
            };

        default:
          // Do nothing.
      }
    }
  }

  /**
   * Checks whether the class has the `_asc` field, either generated for it or inherited from a superclass.
   * `_asc` is only generated on root classes, which get marked with `ASC_ROOT_META`.
   * Retrieving the superclass fields instead (like `findField` does) forces them to be typed during this build, which is slow.
   * @param cls The class to check.
   */
  static function hasAscField(cls:ClassType):Bool
  {
    var rootCls:ClassType = cls;
    while (rootCls.superClass != null)
      rootCls = rootCls.superClass.t.get();

    return rootCls.meta.has(ASC_ROOT_META);
  }

  /**
   * Builds the hscript instance fields for the class. Doesn't do anything if a class extends something.
   * @param cls    The class to build the instance fields for.
   * @return       The hscript instance fields.
   */
  static function buildBaseClassInstanceFields(cls:ClassType):Array<Field>
  {
    if (cls.superClass != null) return [];

    var buildPos = Context.currentPos();

    var ascField:Field = {
      name: '_asc',
      doc: 'The AbstractScriptClass instance which any variable or function calls are redirected to internally.',
      access: [APrivate], // Private instance variable
      meta: [
        {
          name: ':noCompletion',
          pos: buildPos,
        },
        {
          name: ':jignored',
          pos: buildPos
        }
      ],
      kind: FieldType.FVar(useBridge() ? (macro :Null<Dynamic>) : (macro :Null<polymod.hscript._internal.types.PolymodAbstractScriptClass>)),
      pos: buildPos,
    };

    var scriptClassNameField:Field = {
      name: 'getScriptClassName',
      doc: 'Returns the full Polymod/HScript class name attached to this generated class instance.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [],
        ret: macro :Null<String>,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.getScriptClassName(_asc);
          }) : (macro
          {
            @:nullSafety(Off)
            return _asc == null ? null : _asc.fullyQualifiedName;
          }),
      }),
    };

    var skipASCField:Field = {
      name: '_skipAscFrom',
      doc: 'An array of functions from which to skip passing down to the abstract script class. Used the best in combination with `scriptCallSuper`.',
      access: [APrivate], // Private instance variable
      meta: [
        {
          name: ':noCompletion',
          pos: buildPos
        },
        {
          name: ':jignored',
          pos: buildPos
        }
      ],
      kind: FieldType.FVar(macro :Null<Array<String>>),
      pos: buildPos,
    };

    var getField:Field = {
      name: 'scriptGet',
      doc: 'Retrieves the value of a local variable of a scripted class.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [{
          name: 'varName',
          type: macro :String
        }],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.fieldRead(_asc, varName);
          }) : (macro
          {
            return _asc?.fieldRead(varName);
          }),
      }),
    };

    var setField:Field = {
      name: 'scriptSet',
      doc: 'Directly modifies the value of a local variable of a scripted class.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'varName',
            type: macro :String
          },
          {
            name: 'varValue',
            type: macro :Dynamic,
            value: macro null
          }
        ],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.fieldWrite(_asc, varName, varValue);
          }) : (macro
          {
            return _asc?.fieldWrite(varName, varValue);
          }),
      })
    };

    var hasField:Field = {
      name: 'scriptHas',
      doc: 'Determines if a field of a scripted class exists or not.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [{
          name: 'fieldName',
          type: macro :String
        }],
        ret: macro :Bool,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.fieldExists(_asc, fieldName);
          }) : (macro
          {
            return _asc?.fieldExists(fieldName) ?? false;
          }),
      }),
    };

    var callField:Field = {
      name: 'scriptCall',
      doc: 'Calls a function of the scripted class with the given name and arguments.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'funcName',
            type: macro :String
          },
          {
            name: 'funcArgs',
            type: macro :Array<Dynamic>,
            opt: true
          }
        ],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.callFunction(_asc, funcName, funcArgs ?? []);
          }) : (macro
          {
            return _asc?.callFunction(funcName, funcArgs ?? []);
          }),
      }),
    };

    var callSuperField:Field = {
      name: 'scriptCallSuper',
      doc: 'Calls the super function directly, skipping the attached script.',
      access: [APublic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'funcName',
            type: macro :String
          },
          {
            name: 'funcArgs',
            type: macro :Array<Dynamic>,
            opt: true
          }
        ],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            if (_skipAscFrom == null) _skipAscFrom = [];
            return polymod.hscript.PolymodScriptBridge.callSuperFunction(this, funcName, funcArgs ?? []);
          }) : (macro
          {
            var skipAscFrom:Null<Array<String>> = _skipAscFrom;
            if (skipAscFrom == null)
            {
              skipAscFrom = [];
              _skipAscFrom = skipAscFrom;
            }
            skipAscFrom.push(funcName);

            var output:Dynamic = Reflect.callMethod(this, Reflect.field(this, funcName), funcArgs ?? []);
            skipAscFrom.remove(funcName);

            return output;
          }),
      }),
    }

    return [
      ascField,
      scriptClassNameField,
      skipASCField,
      getField,
      setField,
      hasField,
      callField,
      callSuperField
    ];
  }

  /**
   * Builds the hscript static fields for the class, while incorporating backwards compatibility for the old system.
   * @param cls    The class to build the static fields for.
   * @return       The hscript static fields.
   */
  static function buildBaseClassStaticFields(cls:ClassType):Array<Field>
  {
    var underlyingClass:String = formatClassString(cls);
    var complexType:ComplexType = getComplexTypeFromClass(cls);

    // BACKWARDS COMPAT: If a class has the `:hscriptClass` metadata, we should use the class its extending as the underlying class.
    // `scriptInit` returns an instance of that class, so it is typed as that class too; hxcpp turns a cast to the wrong class into `null`.
    if (cls.meta.has(':hscriptClass') && cls.superClass != null)
    {
      var superCls:ClassType = cls.superClass.t.get();
      underlyingClass = formatClassString(superCls);
      complexType = getComplexTypeFromClass(superCls);
    }

    var buildPos = Context.currentPos();

    var isClassField:Field = {
      name: '_isHScriptedClass',
      doc: 'Field used to identify a HScriptedClass.',
      access: [APrivate, AStatic],
      meta: [
        {
          name: ':noCompletion',
          pos: buildPos
        },
        {
          name: ':jignored',
          pos: buildPos
        }
      ],
      pos: buildPos,
      kind: FieldType.FVar(macro :Bool, macro true)
    };

    var listClassesField:Field = {
      name: 'listScriptClasses',
      doc: "Returns a list of all the scripted classes which extend this class.",
      access: [APublic, AStatic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [],
        ret: macro :Array<String>,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.listExtending($v{underlyingClass});
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.listScriptClassesExtending($v{underlyingClass});
          }),
      }),
    };

    var initField:Field = {
      name: 'scriptInit',
      doc: "Initializes a scripted class instance using the given scripted class name and constructor arguments.",
      access: [APublic, AStatic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'args',
            type: macro :...
            Dynamic
          }
        ],
        ret: macro :Null<$complexType>,
        // The whole of this lives in the bridge, so a script names neither the class reference nor the error reporter.
        // This also keeps the code generated for every class small.
        expr: macro
        {
          return cast polymod.hscript.PolymodScriptBridge.instantiate(clsName, $v{underlyingClass}, cast args);
        },
      }),
    }

    var staticGetField:Field = {
      name: 'scriptStaticGet',
      doc: "Retrieves a custom static variable on a scripted class, by the given name.",
      access: [APublic, AStatic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'fieldName',
            type: macro :String
          },
        ],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.staticGet(clsName, fieldName);
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.getScriptClassStaticField(clsName, fieldName);
          })
      })
    };

    var staticSetField:Field = {
      name: 'scriptStaticSet',
      doc: "Sets the value of a custom static variable on a scripted class, by the given name.",
      access: [APublic, AStatic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'fieldName',
            type: macro :String
          },
          {
            name: 'fieldValue',
            type: macro :Dynamic,
            value: macro null
          },
        ],
        ret: macro :Dynamic,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.staticSet(clsName, fieldName, fieldValue);
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.setScriptClassStaticField(clsName, fieldName, fieldValue);
          })
      })
    };

    var staticHasField:Field = {
      name: 'scriptStaticHas',
      doc: 'Determines if a static field of a scripted class exists or not.',
      access: [APublic, AStatic],
      meta: null,
      pos: buildPos,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'fieldName',
            type: macro :String
          }
        ],
        ret: macro :Bool,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.staticHas(clsName, fieldName);
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.hasScriptClassStaticField(clsName, fieldName);
          }),
      }),
    };

    var staticHasFunc:Field = {
      name: 'scriptStaticHasFunc',
      doc: 'Determines if a static function of a scripted class exists or not.',
      access: [APublic, AStatic],
      meta: null,
      pos: buildPos,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'fieldName',
            type: macro :String
          }
        ],
        ret: macro :Bool,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.staticHasFunc(clsName, fieldName);
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.hasScriptClassStaticFunction(clsName, fieldName);
          }),
      }),
    };

    var staticCallField:Field = {
      name: 'scriptStaticCall',
      doc: "Call a custom static function on a scripted class, by the given name, with the given arguments.",
      access: [APublic, AStatic],
      pos: buildPos,
      meta: null,
      kind: FFun({
        args: [
          {
            name: 'clsName',
            type: macro :String
          },
          {
            name: 'funcName',
            type: macro :String
          },
          {
            name: 'funcArgs',
            type: macro :Array<Dynamic>,
            opt: true
          }
        ],
        ret: macro :Null<Dynamic>,
        expr: useBridge() ? (macro
          {
            return polymod.hscript.PolymodScriptBridge.staticCall(clsName, funcName, funcArgs ?? []);
          }) : (macro
          {
            return polymod.hscript._internal.types.PolymodScriptClass.callScriptClassStaticFunction(clsName, funcName, funcArgs ?? []);
          })
      })
    };

    return [
      isClassField,
      listClassesField,
      initField,
      staticGetField,
      staticSetField,
      staticHasField,
      staticHasFunc,
      staticCallField
    ];
  }

  /**
   * The classes the host binary already carries, read from the `dll_import` file hxcpp is given.
   */
  static var hostClasses:Null<Map<String, Bool>> = null;

  /**
   * Whether this class lives in the host rather than in the module being compiled.
   */
  static function isHostClass(clsName:String):Bool
  {
    if (hostClasses == null)
    {
      hostClasses = new Map<String, Bool>();

      var path:Null<String> = Context.definedValue('dll_import');

      if (path != null && sys.FileSystem.exists(path))
      {
        for (line in sys.io.File.getContent(path).split('\n'))
        {
          var trimmed:String = StringTools.trim(line);
          if (StringTools.startsWith(trimmed, 'class ')) hostClasses.set(StringTools.trim(trimmed.substr(6)), true);
        }
      }
    }

    return hostClasses.exists(clsName);
  }

  /**
   * `TypeTools.toComplexType` doesn't properly convert parameters into their underlying types, which results in a compilation error.
   * We need the complex types as a return type for the `Class.scriptInit` function, and as such require underlying types.
   * @param cls   The class to get the ComplexType from.
   */
  static function getComplexTypeFromClass(cls:ClassType):ComplexType
  {
    var params:Array<Type> = [];

    function relocateParameters(type:Type)
    {
      if (type == null) return type;
      return switch (type)
      {
        case TInst(_.get() => classType, p):
          var paramIndex:Int = [for (p in cls.params) p.name].indexOf(classType.name);
          (paramIndex >= 0 ? params[paramIndex] : type.map(relocateParameters));

        default:
          type.map(relocateParameters);
      }
    }

    for (p in cls.params)
    {
      var type:Type = switch (p.t)
      {
        case(TInst(_.get() => classType, _)):
          switch (classType.kind)
          {
            case KTypeParameter(c):
              (c.length > 1 ? Type.TDynamic(null) : c[0]); // With multiple types, using only one results in a compilation error.
            default:
              p.t;
          }
        default:
          p.t;
      }

      params.push(type);
    }

    // If a parameter class points to the previous parameter, make it instead point to the underlying type.
    // See `FlxTypedPath` for an example of such.
    for (i in 0...params.length)
    {
      params[i] = params[i].map(relocateParameters);
    }

    return TPath(cls.toTypePath(params));
  }

  static function formatClassString(cls:ClassType):String
  {
    return cls.pack.copy().concat([cls.name]).join('.');
  }
}
#end
