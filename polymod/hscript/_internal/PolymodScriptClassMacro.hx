package polymod.hscript._internal;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;
import haxe.macro.Type;
import haxe.macro.Type.ClassType;
import polymod.util.MacroUtil;
#end

using StringTools;
using haxe.macro.Tools;

/**
 * Provides a macro which, generates implementations of types so that they can be usable by HScript.
 * We have to do weird shenanigans to make them accessible at runtime though.
 */
class PolymodScriptClassMacro
{
  /**
   * The name for the Haxe resource that stores Generation Metadata.
   */
  static inline final METADATA_RESOURCE_NAME:String = 'PolymodScriptClassMacro_METADATA';

  /**
   * Returns a list of scripted classes that implements the `HScriptedClass` interface.
   * This is here to maintain backwards compatibility from before you were able to extend everything.
   *
   * @return An expression containing a map of superclasses to their scripted classes
   */
  public static macro function listHScriptedClasses():ExprOf<Array<String>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchHScriptedClasses();
  }

  /**
   * @return An expression containing a map of abstract classes to their implementations
   */
  public static macro function listAbstractImpls():ExprOf<Map<String, AbstractImplEntry>>
  {
    if (!onAfterTypingCallbackRegistered)
    {
      onAfterTypingCallbackRegistered = true;
      haxe.macro.Context.onAfterTyping(onAfterTyping);
    }

    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchAbstractImpls();
  }

  /**
   * @return An expression containing a map of each typedef name to
   * the underlying class type.
   */
  public static macro function listClassTypedefs():ExprOf<Map<String, Class<Dynamic>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchClassTypedefs();
  }

  /**
   * @return An expression containing a map of each typedef name to
   * the underlying enum type.
   */
  public static macro function listEnumTypedefs():ExprOf<Map<String, Enum<Dynamic>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchEnumTypedefs();
  }

  /**
   * @return An expression containing a mapping of each package to what classes are in said package.
   */
  public static macro function listPackagesList():ExprOf<Map<String, Array<String>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchPackagesList();
  }

  /**
   * @return An expression containing a map of each interface package name and the data for it needed for it to be constructed at runtime.
   */
  public static macro function listInterfaceImpls():ExprOf<Map<String, Array<Dynamic>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }
    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchInterfaceImpls();
  }

  /**
   * @return An expression containing a map of each class package and the interfaces it extends.
   * We aren't able to resolve this at runtime so we use a macro.
   */
  public static macro function listClassesExtendingInterfaces():ExprOf<Map<String, Array<String>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }
    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchClassesExtendingInterfaces();
  }

  /**
   * @return An expression containing a map of classes,
   * their static functions that are suitable as static extensions and their signature type.
   */
  public static macro function listStaticExtensionClasses():ExprOf<Map<String, Array<StaticExtensionEntry>>>
  {
    if (!onGenerateCallbackRegistered)
    {
      onGenerateCallbackRegistered = true;
      haxe.macro.Context.onGenerate(onGenerate);
    }

    return macro polymod.hscript._internal.PolymodScriptClassMacro.fetchStaticExtensionClasses();
  }

  #if macro
  static var onGenerateCallbackRegistered:Bool = false;
  static var onAfterTypingCallbackRegistered:Bool = false;
  static var packageEntries:Map<String, Array<String>> = [];

  static function onGenerate(allTypes:Array<haxe.macro.Type>)
  {
    packageEntries.clear();

    var hscriptedClassType:ClassType = MacroUtil.getClassType('polymod.hscript.HScriptedClass');
    var hscriptedClassEntries:Array<String> = [];

    // Reset these, since onGenerate persists across multiple builds.
    var abstractImplEntries:Array<Array<String>> = [];
    var typedefEntries:{classes:Array<Array<String>>, enums:Array<Array<String>>} = {
        classes: [],
        enums: []
      };
    var interfaces:Map<String, Array<Dynamic>> = [];
    var classesExtendingInterfaces:Map<String, Array<String>> = [];
    var staticExtensions:Map<String, Array<StaticExtensionEntry>> = [];
    var interfaceCount:Int = 0;

    var startTime:Float = Sys.time();

    for (type in allTypes)
    {
      switch (type)
      {
        case TInst(t, _params):
          var classType:ClassType = t.get();
          var classPack:String = classType.pack.join('.');
          var classPath:String = t.toString();

          if (classType.isInterface)
          {
            var interfacePath:String = t.toString();

            if (_params.length > 0) continue;

            var interfaceFields:Array<ClassField> = classType.fields.get();
            var staticFields:Array<ClassField> = classType.statics.get();
            var extend:Array<String> = [for (inter in classType.interfaces) inter.t.toString()];

            // We can't use the typedefs from `Expr` as they throw an error, so we have to define our own info to process later.
            var fieldDecls:Array<InterfaceFieldDecl> = [];

            for (field in interfaceFields)
            {
              if (field.meta.get().length > 0) continue;

              var fieldAccess:Array<String> = [];
              var fieldKind:Null<String> = null;
              var fieldKindParams:Dynamic = null;

              if (field.isPublic)
                fieldAccess.push('public');
              else
                fieldAccess.push('private');

              if (staticFields.contains(field))
                fieldAccess.push('static');

              switch (field.kind)
              {
                case FVar(read, write):
                  var getAccess = fetchVarAccess(read);
                  var setAccess = fetchVarAccess(write);

                  fieldKind = 'var';
                  fieldKindParams = {
                    get: getAccess ?? 'get',
                    set: setAccess ?? 'set',
                    isFinal: field.isFinal,
                  }
                case FMethod(k):
                  if (k != MethNormal) continue;

                  var args:Array<String> = [];
                  switch (field.type)
                  {
                    case TFun(funcArgs, ret):
                      for (arg in funcArgs)
                      {
                        args.push(arg.name);
                      }
                    default:
                  }
                  fieldKind = 'method';
                  fieldKindParams = {
                    args: args,
                  }
              }

              var fieldDecl:InterfaceFieldDecl = {
                name: field.name,
                access: fieldAccess,
                kind: fieldKind,
                kindParams: fieldKindParams,
              }
              fieldDecls.push(fieldDecl);
            }
            interfaceCount++;
            interfaces.set(interfacePath, [fieldDecls, extend]);
          }
          else
          {
            if (MacroUtil.implementsInterface(classType, hscriptedClassType))
            {
              var superClass:Null<ClassType> = classType.superClass != null ? classType.superClass.t.get() : null;

              if (superClass == null) throw 'No superclass for ' + classPath;

              var superClassPath:String = superClass.pack.concat([superClass.name]).join(".");
              hscriptedClassEntries.push(superClassPath);
            }

            var interfacesImplemented:Array<Ref<ClassType>> = [for (inter in classType.interfaces) inter.t];
            var superCls:ClassType = classType.superClass?.t?.get() ?? null;
            while (superCls != null)
            {
              var superClassInterfaces:Array<Ref<ClassType>> = [for (inter in superCls.interfaces) inter.t];
              interfacesImplemented = interfacesImplemented.concat(superClassInterfaces);

              superCls = superCls.superClass?.t?.get() ?? null;
            }

            // Only append classes that actually implement interfaces.
            if (interfacesImplemented.length > 0)
            {
              // Store all unique interfaces that this class has.
              var extend:Array<String> = [];
              for (implement in interfacesImplemented)
              {
                if (implement.get().params.length > 0) continue;

                var interfacePath:String = implement.toString();

                if (!extend.contains(interfacePath)) extend.push(interfacePath);

                var superInterfaces:Array<String> = MacroUtil.listSuperInterfaces(implement.get());
                for (superInt in superInterfaces)
                {
                  if (!extend.contains(superInt)) extend.push(superInt);
                }
              }
              classesExtendingInterfaces.set(classPath, extend);
            }

            if (
              !(
                classType.isExtern
                || classType.isAbstract
                || classType.isPrivate
                || classPack.startsWith('polymod')
                || classPath.endsWith('_Impl_')
                || classType.meta.has(':generic')
              )
              && classType.params.length == 0
            )
            {
              var entry:Array<StaticExtensionEntry> = staticExtensions.get(classPath) ?? [];
              var staticFields:Array<ClassField> = classType.statics.get();
              for (field in staticFields)
              {
                // Get rid of any fields that are neither methods nor inaccessible to reflection.
                if (!field.kind.match(FMethod(MethNormal | MethInline))) continue;
                if (field.isExtern || field.isAbstract) continue;
                if (field.meta.has(':unreflective') || field.meta.has(':noUsing') || field.meta.has(':native') || field.meta.has(':hlNative')) continue;
                if (field.name.startsWith('get_') || field.name.startsWith('set_')) continue;
                if (MacroUtil.isPatchField(field.name)) continue;

                final RESERVED_NAMES:Array<String> = [
                  'scriptInit',
                  'scriptStaticGet',
                  'scriptStaticSet',
                  'scriptStaticHas',
                  'scriptStaticHasFunc',
                  'scriptStaticCall',
                ];
                if (RESERVED_NAMES.contains(field.name)) continue;

                switch (Context.follow(field.type))
                {
                  case TFun(args, _) if (args.length > 0):
                    var flwType:Type = Context.followWithAbstracts(args[0].t);
                    var firstArgTypeName:Null<String> = null;
                    switch (flwType)
                    {
                      case TInst(_.toString() => name, _) | TEnum(_.toString() => name, _) | TAbstract(_.toString() => name, _):
                        // No way to infer type parameters on runtime.
                        if (!Lambda.exists(field.params, (tp) -> tp.t.toString() == name))
                        {
                          firstArgTypeName = name;
                        }
                      default:
                    }
                    entry.push({
                      name: field.name,
                      signatureTypeName: firstArgTypeName
                    });
                    staticExtensions.set(classPath, entry);
                  default:
                }
              }
            }
          }

          addPackageClass(classPack, classPath);
        case TType(t, _params):
          var typedefPath:String = t.toString();
          var typedefTarget:Type = Context.followWithAbstracts(type);

          switch (typedefTarget)
          {
            case TAnonymous(_):
              // Ignore typedefs to anonymous structures.
              continue;
            case TDynamic(_):
              // Ignore typedefs to Dynamic.
              continue;
            case TFun(_args, _ret):
              // Ignore typedefs to functions.
              continue;

            case TAbstract(t, _params):
              var targetPath:String = t.toString();

              var entryData = [typedefPath, targetPath];

              typedefEntries.classes.push(entryData);
              addPackageClass(t.get().pack.join('.'), targetPath);
            case TEnum(t, _params):
              var targetEnum:EnumType = t.get();
              var targetEnumPath:String = '${targetEnum.pack.concat([targetEnum.name]).join(".")}';

              var entryData = [typedefPath, targetEnumPath];

              typedefEntries.enums.push(entryData);
              addPackageClass(targetEnum.pack.join('.'), targetEnumPath);
            case TInst(t, _params):
              var targetClass:ClassType = t.get();
              var targetClassPath:String = '${targetClass.pack.concat([targetClass.name]).join(".")}';

              var entryData = [typedefPath, targetClassPath];

              typedefEntries.classes.push(entryData);
              addPackageClass(targetClass.pack.join('.'), targetClassPath);
            default:
              // Unknown typedef target type?
              trace('TYPEDEF: ${typedefPath} -> ${typedefTarget}');
          }

        case TAbstract(t, _params):
          // Perform additional processing on abstracts classes to ensure they can be accessed at runtime.

          var abstractPath:String = t.toString();
          var abstractType = t.get();
          var abstractPack:String = abstractType.pack.join('.');
          var abstractImpl = abstractType.impl?.get();

          if (abstractImpl == null)
          {
            // If the abstract doesn't have an implementation, it's usually an extern or something, so we always want to ignore it.
            continue;
          }

          var abstractImplPath:String = abstractType.impl?.toString() ?? '';

          var polymodImplPath:String = 'polymod.hscript._internal._abstract.${abstractPath}_PolymodImpl_';
          var hasPolymodImpl:Bool = false;

          try
          {
            Context.getType(polymodImplPath);
            hasPolymodImpl = true;
          }
          catch (e) {}

          var entryData = [
            abstractPath,
            abstractImplPath,
            hasPolymodImpl ? polymodImplPath : null
          ];

          abstractImplEntries.push(entryData);
          addPackageClass(abstractPack, abstractPath);
        default:
          continue;
      }
    }

    var metaData = {
      hscriptedClasses: hscriptedClassEntries,
      abstractImpls: abstractImplEntries,
      typedefs: typedefEntries,
      packages: packageEntries,
      interfaceEntries: interfaces,
      extendingInterfaces: classesExtendingInterfaces,
      staticExtensionCandidates: staticExtensions
    };

    var metaDataHXSF = haxe.Serializer.run(metaData);
    Context.addResource(METADATA_RESOURCE_NAME, haxe.io.Bytes.ofString(metaDataHXSF));

    var endTime:Float = Sys.time();

    var duration:Float = endTime - startTime;

    Context.info('PolymodScriptClassMacro: '
      + 'Registered ${abstractImplEntries.length} abstract impls, '
      + '${typedefEntries.classes.length + typedefEntries.enums.length} typedefs, '
      + '${interfaceCount} interfaces '
      + 'in ${duration} sec.',
      Context.currentPos());
  }

  /**
   * Copies C++ include metadata from types referenced by an abstract implementation.
   */
  static function addCppIncludes(metadata:Array<MetadataEntry>, target:Array<MetadataEntry>):Void
  {
    for (entry in metadata)
    {
      if (entry.name != ':include') continue;

      var entryKey:String = [for (param in entry.params) haxe.macro.ExprTools.toString(param)].join(',');
      var alreadyAdded:Bool = false;

      for (existing in target)
      {
        if (existing.name != ':include') continue;

        var existingKey:String = [for (param in existing.params) haxe.macro.ExprTools.toString(param)].join(',');
        if (existingKey == entryKey)
        {
          alreadyAdded = true;
          break;
        }
      }

      if (!alreadyAdded)
      {
        target.push({
          name: entry.name,
          params: entry.params,
          pos: Context.currentPos()
        });
      }

      var cppIncludeExists:Bool = false;
      for (existing in target)
      {
        if (existing.name != ':cppInclude') continue;
        var existingKey:String = [for (param in existing.params) haxe.macro.ExprTools.toString(param)].join(',');
        if (existingKey == entryKey)
        {
          cppIncludeExists = true;
          break;
        }
      }

      if (!cppIncludeExists)
      {
        target.push({
          name: ':cppInclude',
          params: entry.params,
          pos: Context.currentPos()
        });
      }
    }
  }

  static function collectCppIncludes(type:Type, includes:Array<MetadataEntry>, visited:Map<String, Bool>):Void
  {
    switch (type)
    {
      case TInst(ref, params):
        var key:String = 'class:${haxe.macro.TypeTools.toString(type)}';
        if (visited.exists(key)) return;
        visited.set(key, true);

        addCppIncludes(ref.get().meta.get(), includes);
        for (param in params) collectCppIncludes(param, includes, visited);

      case TEnum(ref, params):
        var key:String = 'enum:${haxe.macro.TypeTools.toString(type)}';
        if (visited.exists(key)) return;
        visited.set(key, true);

        addCppIncludes(ref.get().meta.get(), includes);
        for (param in params) collectCppIncludes(param, includes, visited);

      case TType(ref, params):
        var key:String = 'typedef:${haxe.macro.TypeTools.toString(type)}';
        if (visited.exists(key)) return;
        visited.set(key, true);

        var def = ref.get();
        addCppIncludes(def.meta.get(), includes);
        collectCppIncludes(def.type, includes, visited);
        for (param in params) collectCppIncludes(param, includes, visited);

      case TAbstract(ref, params):
        var key:String = 'abstract:${haxe.macro.TypeTools.toString(type)}';
        if (visited.exists(key)) return;
        visited.set(key, true);

        var abstractType = ref.get();
        addCppIncludes(abstractType.meta.get(), includes);
        collectCppIncludes(abstractType.type, includes, visited);

        if (abstractType.impl != null)
        {
          var implType = abstractType.impl.get();
          addCppIncludes(implType.meta.get(), includes);

          for (field in implType.fields.get())
            collectCppIncludes(field.type, includes, visited);

          for (field in implType.statics.get())
            collectCppIncludes(field.type, includes, visited);
        }

        for (param in params) collectCppIncludes(param, includes, visited);

      case TFun(args, ret):
        for (arg in args) collectCppIncludes(arg.t, includes, visited);
        collectCppIncludes(ret, includes, visited);

      case TAnonymous(ref):
        var key:String = 'anonymous:${haxe.macro.TypeTools.toString(type)}';
        if (visited.exists(key)) return;
        visited.set(key, true);

        for (field in ref.get().fields)
          collectCppIncludes(field.type, includes, visited);

      case TDynamic(inner):
        if (inner != null) collectCppIncludes(inner, includes, visited);

      default:
    }
  }

  static function onAfterTyping(types:Array<ModuleType>):Void
  {
    var startTime:Float = Sys.time();

    var count:Int = 0;

    for (type in types)
    {
      var fields:Array<Field> = [];

      switch (type)
      {
        case TAbstract(a):
          var abstractPath = a.toString();
          var abstractType = a.get();

          if (abstractType.impl == null)
          {
            // Only a few classes end up here, generally ones that are implemented directly in code.
            // Includes like StdTypes.Float, StdTypes.Dynamic, StdTypes.Void, cpp.Int16, cpp.SizeT, Class, Enum
            continue;
          }
          else
          {
            var abstractImplType = abstractType.impl.get();
            var abstractImplStatics:Array<ClassField> = abstractImplType.statics.get();

            var cppIncludes:Array<MetadataEntry> = [];
            var visitedCppTypes:Map<String, Bool> = [];
            addCppIncludes(abstractType.meta.get(), cppIncludes);
            addCppIncludes(abstractImplType.meta.get(), cppIncludes);

            for (field in abstractImplType.fields.get())
              collectCppIncludes(field.type, cppIncludes, visitedCppTypes);

            for (field in abstractImplStatics)
              collectCppIncludes(field.type, cppIncludes, visitedCppTypes);

            var isAbstractImplExtern = abstractImplType.isExtern;
            if (isAbstractImplExtern)
            {
              // TODO: abstract externs tend to be problematic and cause lots of build errors,
              // so we just skip them for now. If you can find a fix, feel free.
              continue;
            }

            for (field in abstractImplStatics)
            {
              collectCppIncludes(field.type, cppIncludes, visitedCppTypes);

              switch (field.kind)
              {
                case FVar(read, write):
                  var canGet:Bool = read == AccInline || read == AccNormal;
                  if (read == AccCall)
                  {
                    var getter:Null<ClassField> = null;
                    for (f in abstractImplStatics)
                    {
                      if (f.name == 'get_${field.name}')
                      {
                        getter = f;
                        break;
                      }
                    }

                    if (getter == null)
                    {
                      throw 'Getter is null?';
                    }

                    switch (getter.type)
                    {
                      case TFun(args, _):
                        if (args.length != 0) continue;
                      default:
                        throw 'Getter has an unknown type?';
                    }

                    canGet = true;
                  }

                  var canSet:Bool = write == AccNormal;
                  if (write == AccCall)
                  {
                    var setter:Null<ClassField> = null;
                    for (f in abstractImplType.statics.get())
                    {
                      if (f.name == 'set_${field.name}')
                      {
                        setter = f;
                        break;
                      }
                    }

                    if (setter == null)
                    {
                      throw 'Setter is null?';
                    }

                    switch (setter.type)
                    {
                      case TFun(args, _):
                        if (args.length != 1) continue;
                      default:
                        throw 'Setter has an unknown type?';
                    }

                    canSet = true;
                  }

                  if (canGet || canSet)
                  {
                    fields.push(
                      {
                        pos: Context.currentPos(),
                        name: field.name,
                        access: [Access.APublic, Access.AStatic],
                        kind: FProp(canGet ? 'get' : 'never', canSet ? 'set' : 'never', (macro :Dynamic), null)
                      });

                    var fieldExpr:Expr = null;
                    try
                    {
                      // when this fails, this should mean that we are dealing with an enum abstract
                      // so we need to handle it differently
                      var fullPath:String = '${abstractType.module}.${abstractType.name}';
                      Context.getType(fullPath);
                      fieldExpr = Context.parse('${fullPath}.${field.name}', Context.currentPos());
                    }
                    catch (_)
                    {
                      fieldExpr = Context.getTypedExpr(field.expr());
                    }

                    if (canGet)
                    {
                      fields.push(
                        {
                          pos: Context.currentPos(),
                          name: 'get_${field.name}',
                          access: [Access.APublic, Access.AStatic],
                          kind: FFun(
                            {
                              args: [],
                              ret: null,
                              expr: macro
                              {@:privateAccess return ${fieldExpr};}
                            })
                        });
                    }

                    if (canSet)
                    {
                      fields.push(
                        {
                          pos: Context.currentPos(),
                          name: 'set_${field.name}',
                          access: [Access.APublic, Access.AStatic],
                          kind: FFun(
                            {
                              args: [
                                {name: 'value'}],
                              ret: null,
                              expr: macro
                              {@:privateAccess return ${fieldExpr} = value;}
                            })
                        });
                    }
                  }

                case FMethod(k):
                  if (k != MethInline) continue;
                  if (abstractPath.startsWith('cpp')) continue;
                  if (abstractPath.startsWith('hl')) continue;
                  if (abstractPath.startsWith('flixel.graphics.atlas.HashOrArray')) continue; // has to be ragebait
                  if (abstractType.isPrivate) continue;

                  switch (field.type)
                  {
                    case TFun(args, ret):
                      if (args.length == 0 || args[0].name != 'this') continue;

                      var fieldArgs = [for (a in args.slice(1)) {name: a.name, type: null}];

                      var absType = TPath(
                        {
                          pack: abstractType.pack,
                          name: abstractType.module.split('.').pop(),
                          sub: abstractType.name,
                          params: [for (_ in abstractType.params) TPType((macro :Dynamic))]
                        });

                      var isVoid = haxe.macro.TypeTools.toString(ret) == 'Void';
                      var callExprString = '${isVoid ? '' : 'returnValue = '}__typedThis.${field.name}(${[for (a in fieldArgs) a.name].join(', ')})';

                      fields.push(
                        {
                          pos: Context.currentPos(),
                          name: field.name,
                          access: [Access.APublic, Access.AStatic],
                          kind: FFun(
                            {
                              args: [
                                {name: '__interp', type: (macro :polymod.hscript._internal.Interp)},
                                {name: '__expr', type: (macro :polymod.hscript._internal.Expr)},
                                {name: '__this', type: (macro :Dynamic)}
                              ].concat(fieldArgs),
                              ret: (macro :Dynamic),
                              expr: macro
                              {
                                var __typedThis = (__this : $absType); // we do this instead of typing __this in the parameter because of haxe.Rest edge case
                                var returnValue:Dynamic = null;
                                @:privateAccess ${Context.parse(callExprString, Context.currentPos())};
                                @:privateAccess __interp.assignValue(__expr, __typedThis, true);
                                return returnValue;
                              }
                            }),
                          // dont generate warnings for this function
                          meta: [
                            {
                              pos: Context.currentPos(),
                              params: [macro "-WAll"],
                              name: ':haxe.warning'
                            }
                          ]
                        });

                    default:
                      throw 'Method is not a function?';
                  }

                default:
                  continue;
              }
            }

            if (fields.length == 0) continue;

            Context.defineType(
              {
                pos: Context.currentPos(),
                pack: ['polymod', 'hscript', '_internal', '_abstract'].concat(abstractType.pack),
                name: '${abstractType.name}_PolymodImpl_', // we need to give them a different name, because else types with an empty package will not work
                kind: TDClass(null, [], false, false, false),
                fields: fields,
                meta: cppIncludes
              }, 'polymod.hscript._internal.PolymodScriptClassMacro');

            count++;
          }
        default:
          continue;
      }
    }

    var endTime:Float = Sys.time();

    var duration:Float = endTime - startTime;

    if (count > 0)
    {
      Context.info('PolymodScriptClassMacro: Created ${count} custom abstract implementations in ${duration} sec.', Context.currentPos());
    }
  }

  static function addPackageClass(pack:String, cls:String):Void
  {
    if (pack == "") return; // Don't store classes without a package.

    var list:Array<String> = packageEntries.get(pack) ?? [];
    if (!list.contains(cls))
    {
      list.push(cls);
      packageEntries.set(pack, list);
    }
  }

  static function fetchVarAccess(access:haxe.macro.Type.VarAccess):Null<String>
  {
    return switch (access)
    {
      case AccNormal: 'default';
      case AccNo: 'null';
      case AccNever: 'never';
      default: null;
    }
  }
  #end

  static var _metadata:Dynamic = null;

  static function fetchMetadata():Dynamic
  {
    if (_metadata != null) return _metadata;

    var metaDataHXSF:String = haxe.Resource.getString(METADATA_RESOURCE_NAME);
    _metadata = haxe.Unserializer.run(metaDataHXSF);
    return _metadata;
  }

  public static function fetchHScriptedClasses():Array<String>
  {
    var metaData = fetchMetadata();

    if (metaData.hscriptedClasses != null)
    {
      return metaData.hscriptedClasses;
    }
    else
    {
      throw 'No hscriptedClasses found in PolymodScriptClassMacro!';
    }
  }

  public static function fetchAbstractImpls():Map<String, AbstractImplEntry>
  {
    var metaData = fetchMetadata();

    if (metaData.abstractImpls != null)
    {
      var result:Map<String, AbstractImplEntry> = [];

      // Each element is formatted as `[abstractPath, abstractImplPath, ?abstractPolymodImplPath]`.

      var abstractImpls:Array<Array<String>> = cast metaData.abstractImpls;
      for (element in abstractImpls)
      {
        if (element.length != 3)
        {
          throw 'Malformed element in abstractImpls: ' + element;
        }

        var abstractPath:String = element[0];
        var abstractImplPath:String = element[1];
        var abstractPolymodImplPath:Null<String> = element[2];
        #if js
        var abstractImplType:Null<Class<Dynamic>> = resolveClass(abstractPath);
        #else
        var abstractImplType:Null<Class<Dynamic>> = cast Type.resolveClass(abstractImplPath);
        #end

        if (abstractImplType == null)
        {
          // If the abstract type was found at compile time, but couldn't resolve at runtime,
          // it probably got optimized out.
          // We'll have to construct a PolymodStaticAbstractReference for it later.
        }

        var abstractPolymodImplType:Null<Class<Dynamic>> = null;

        if (abstractPolymodImplPath != null)
        {
          abstractPolymodImplType = cast Type.resolveClass(abstractPolymodImplPath);
        }

        result.set(abstractPath,
          {
            cls: abstractImplType,
            polymodCls: abstractPolymodImplType
          });
      }

      return result;
    }
    else
    {
      throw 'No abstractImpls found in PolymodScriptClassMacro!';
    }
  }

  public static function fetchClassTypedefs():Map<String, Class<Dynamic>>
  {
    var metaData = fetchMetadata();

    if (metaData.typedefs?.classes != null)
    {
      var result:Map<String, Class<Dynamic>> = [];

      var typedefs:Array<Array<String>> = cast metaData.typedefs.classes;
      for (element in typedefs)
      {
        if (element.length != 2)
        {
          throw 'Malformed element in class typedefs: ' + element;
        }

        var fieldPath:String = element[0];
        var reflectClassPath:String = element[1];
        var reflectClass:Class<Dynamic> = cast Type.resolveClass(reflectClassPath);

        result.set(fieldPath, reflectClass);
      }

      return result;
    }
    else
    {
      throw 'No typedefs of classes found in PolymodScriptClassMacro!';
    }
  }

  public static function fetchEnumTypedefs():Map<String, Enum<Dynamic>>
  {
    var metaData = fetchMetadata();

    if (metaData.typedefs?.enums != null)
    {
      var result:Map<String, Enum<Dynamic>> = [];

      var typedefs:Array<Array<String>> = cast metaData.typedefs.enums;
      for (element in typedefs)
      {
        if (element.length != 2)
        {
          throw 'Malformed element in enum typedefs: ' + element;
        }

        var fieldPath:String = element[0];
        var reflectEnumPath:String = element[1];
        var reflectEnum:Enum<Dynamic> = cast Type.resolveEnum(reflectEnumPath);

        result.set(fieldPath, reflectEnum);
      }

      return result;
    }
    else
    {
      throw 'No typedefs of enums found in PolymodScriptClassMacro!';
    }
  }

  public static function fetchPackagesList():Map<String, Array<String>>
  {
    var metaData = fetchMetadata();

    if (metaData.packages != null)
    {
      return metaData.packages;
    }
    return [];
  }

  public static function fetchInterfaceImpls():Map<String, Array<Dynamic>>
  {
    var metadata = fetchMetadata();

    return metadata.interfaceEntries;
  }

  public static function fetchClassesExtendingInterfaces():Map<String, Array<String>>
  {
    var metadata = fetchMetadata();

    return metadata.extendingInterfaces;
  }

  public static function fetchStaticExtensionClasses():Map<String, Array<StaticExtensionEntry>>
  {
    var metadata = fetchMetadata();

    return metadata.staticExtensionCandidates;
  }

  #if js
  static var PACKAGE_NAME_INVALID = ~/[^.a-zA-Z0-9]/;

  // Fucked up workaround, volatile and could break at any moment.
  static function resolveClass(clsName:String):Class<Dynamic>
  {
    // Sanitize just in case someone tries to exploit this.
    var sanitizedName = PACKAGE_NAME_INVALID.replace(clsName, '');
    var parsedName = StringTools.replace(sanitizedName, '.', '_');
    try
    {
      return js.Syntax.code('eval({0})', parsedName);
    }
    catch (e)
    {
      return null;
    }
  }
  #end
}

typedef AbstractImplEntry =
{
  cls:Class<Dynamic>,
  polymodCls:Null<Class<Dynamic>>,
};

typedef InterfaceFieldDecl =
{
  var name:String;
  var access:Array<String>;
  var kind:String;
  var kindParams:Dynamic;
}

typedef StaticExtensionEntry =
{
  var name:String;
  var signatureTypeName:Null<String>;
}
