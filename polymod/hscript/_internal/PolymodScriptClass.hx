package polymod.hscript._internal;

import thx.semver.Version;
import haxe.ds.ObjectMap;
import polymod.Polymod.BackwardsCompatibilityInfo;
import polymod.hscript._internal.Expr.EnumDecl;
import polymod.hscript._internal.Expr.ModuleType;
import polymod.hscript._internal.Expr.ClassDecl;
import polymod.hscript._internal.Expr.ClassImport;
import polymod.hscript._internal.Expr.FieldDecl;
import polymod.hscript._internal.Expr.FunctionDecl;
import polymod.hscript._internal.Expr.VarDecl;
import polymod.hscript._internal.Printer;
import polymod.util.Util;
import polymod.util.ThreadSafety.SafeMap;

using Lambda;
using StringTools;

/**
 * Provides handlers for scripted classes
 * Based on code by Ian Harrigan
 * @see https://github.com/ianharrigan/hscript-ex
 */
@:access(polymod.hscript._internal.Interp)
@:allow(polymod.Polymod)
class PolymodScriptClass
{
  /*
   * STATIC VARIABLES
   */

  private static final scriptInterp:Interp = new Interp(null, null);

  /**
   * Whether scripts have been fully initalized and are ready to be used.
   */
  public static var scriptsInitialized:Bool = false;

  /**
   * Provide a class name along with a corresponding class to override imports.
   * You can set the value to `null` to prevent the class from being imported.
   */
  public static final importOverrides:Map<String, Class<Dynamic>> = new Map<String, Class<Dynamic>>();

  #if POLYMOD_WHITE_LIST
  /**
   * only explicitly whitelisted import paths are allowed.
   * Array containing whitelisted import paths.
   */
  public static final importWhitelist:Array<String> = [];
  #end

  /**
   * Remaps static fields per class to an optional `aliasName` and/or `aliasClass`.
   */
  public static final staticFieldOverrides:ObjectMap<Dynamic, Map<String, {?aliasName:String, ?aliasClass:Class<Dynamic>}>> = new ObjectMap<Dynamic, Map<String, {?aliasName:String, ?aliasClass:Class<Dynamic>}>>();

  /**
   * Provide a class name along with a corresponding class to import it in every scripted class.
   */
  public static final defaultImports:Map<String, Class<Dynamic>> = new Map<String, Class<Dynamic>>();

  /**
   * Provide a class name along with a corresponding class to use as a static extension in every scripted class.
   */
  public static final defaultUsings:Map<String, Class<Dynamic>> = new Map<String, Class<Dynamic>>();

  /**
   * Provides a list of full class paths that have since been changed from the given version number key.
   */
  public static final backwardsCompatibilityImports:Map<String, {cls:Class<Dynamic>, info:BackwardsCompatibilityInfo}> = new Map<String, {cls:Class<Dynamic>, info:BackwardsCompatibilityInfo}>();

  /**
   * Provide a class with an array of its static fields to blacklist them.
   * Blacklisted fields cannot be gotten or set.
   */
  public static final blacklistedStaticFields:ObjectMap<Dynamic, Array<String>> = new ObjectMap<Dynamic, Array<String>>();

  /**
   * Provide a class name with an array of its instance fields to blacklist them.
   * Needs to be a string map because class instances won't point to the same reference.
   * Blacklisted fields cannot be gotten or set.
   */
  public static final blacklistedInstanceFields:Map<String, Array<String>> = new Map<String, Array<String>>();

  /*
   * List of blacklisted full package script classes that aren't able to be imported.
   * Cleared everytime scripts are reset.
   */
  public static var blacklistedScriptClasses:Array<String> = [];

  /**
   * Provide a scripted class with an array of its static fields to blacklist them.
   * Blacklisted fields cannot be gotten or set.
   */
  public static final blacklistedScriptClassStaticFields:Map<String, Array<String>> = new Map<String, Array<String>>();

  /**
   * Provide a scripted class with an array of its static fields to blacklist them.
   * Blacklisted fields cannot be gotten or set.
   */
  public static final blacklistedScriptClassInstanceFields:Map<String, Array<String>> = new Map<String, Array<String>>();

  /**
   * Field names that may not be reached even through a receiver whose type is not known.
   */
  public static final blacklistedDynamicFieldNames:Map<String, Bool> = new Map<String, Bool>();

  /**
   * Bumped whenever a blacklist changes, so anything caching a lookup can tell it went stale.
   */
  public static var blacklistGeneration(default, null):Int = 0;

  /**
   * `blacklistedStaticFields` re-keyed by class name, since a compiled script only knows names.
   */
  static var staticFieldsByNameCache:Null<Map<String, Array<String>>> = null;

  /**
   * Class name to every blacklisted instance field it has, inherited ones included.
   */
  static var resolvedInstanceFields:SafeMap<Array<String>> = new SafeMap<Array<String>>();

  /**
   * Throw away everything derived from the blacklists. Call after changing one.
   */
  public static function bumpBlacklistGeneration():Void
  {
    blacklistGeneration++;
    staticFieldsByNameCache = null;
    resolvedInstanceFields.clear();
  }

  /**
   * The blacklisted static fields, keyed by class name instead of by class.
   */
  public static function staticFieldsByName():Map<String, Array<String>>
  {
    if (staticFieldsByNameCache != null) return staticFieldsByNameCache;

    var result:Map<String, Array<String>> = new Map<String, Array<String>>();

    for (cls in blacklistedStaticFields.keys())
    {
      var name:Null<String> = null;
      try
      {
        name = Type.getClassName(cls);
      }
      catch (_:Dynamic) {}

      if (name == null) continue;
      result.set(name, blacklistedStaticFields.get(cls));
    }

    staticFieldsByNameCache = result;
    return result;
  }

  /**
   * Every name an instance of this class could be blacklisted under, itself first.
   */
  static function ancestorsOf(clsName:String):Array<String>
  {
    var result:Array<String> = [clsName];

    var cls:Null<Class<Dynamic>> = null;
    try
    {
      cls = Type.resolveClass(clsName);
    }
    catch (_:Dynamic) {}

    // A hand written script could name a class that is its own super, so do not trust the chain.
    var depth:Int = 0;
    while (cls != null && depth++ < 64)
    {
      try
      {
        cls = Type.getSuperClass(cls);
      }
      catch (_:Dynamic)
      {
        break;
      }

      if (cls == null) break;

      var name:Null<String> = Type.getClassName(cls);
      if (name == null || result.contains(name)) break;

      result.push(name);
    }

    return result;
  }

  /**
   * Every blacklisted instance field reachable on this class.
   */
  public static function blacklistedInstanceFieldsOf(clsName:String):Array<String>
  {
    var cached:Null<Array<String>> = resolvedInstanceFields.get(clsName);
    if (cached != null) return cached;

    var result:Array<String> = [];

    for (name in ancestorsOf(clsName))
    {
      var fields:Null<Array<String>> = blacklistedInstanceFields.get(name);
      if (fields == null) continue;

      for (field in fields)
        if (!result.contains(field)) result.push(field);
    }

    resolvedInstanceFields.set(clsName, result);
    return result;
  }

  /**
   * Whether this field is blacklisted on this exact class, ignoring what it inherits.
   */
  public static function isBlacklistedFieldExact(clsName:String, field:String):Bool
  {
    if (clsName == null || clsName.length == 0) return false;

    var statics:Null<Array<String>> = staticFieldsByName().get(clsName);
    if (statics != null && statics.contains(field)) return true;

    var fields:Null<Array<String>> = blacklistedInstanceFields.get(clsName);
    return fields != null && fields.contains(field);
  }

  /**
   * Whether this field is blacklisted on this class or on anything it extends.
   */
  public static function isBlacklistedField(clsName:String, field:String):Bool
  {
    if (clsName == null || clsName.length == 0) return false;

    var statics:Null<Array<String>> = staticFieldsByName().get(clsName);
    if (statics != null && statics.contains(field)) return true;

    return blacklistedInstanceFieldsOf(clsName).contains(field);
  }

  /**
   * Every field name any blacklist mentions.
   */
  public static function blacklistedFieldNames():Map<String, Bool>
  {
    var result:Map<String, Bool> = new Map<String, Bool>();

    for (fields in staticFieldsByName())
      for (field in fields)
        result.set(field, true);

    for (fields in blacklistedInstanceFields)
      for (field in fields)
        result.set(field, true);

    for (field in blacklistedDynamicFieldNames.keys())
      result.set(field, true);

    return result;
  }

  /*
   * STATIC METHODS
   */
  /**
   * Register a scripted class by parsing the text of that script.
   */
  static function registerScriptClassByString(body:String, ?path:String):Void
  {
    scriptInterp.addModule(body, path == null ? 'hscriptClass' : 'hscriptClass($path)');
  }

  /**
   * STATIC PROPERTIES
   */


  /**
   * Defines a list of classes that implement `HScriptedClass`
   * This is here for backwards compatibility before being able to extend everything deprecating this interface.
   *
   * If a class implemented this interface before this change, then calling `init` or `scriptInit` will initialize the script.
   * Otherwise, it will call the original static function of class.
   */
  public static var hscriptedClassesImpls(get, never):Array<String>;

  static function get_hscriptedClassesImpls():Array<String>
  {
    if (_hscriptedClassesImpls == null)
    {
      _hscriptedClassesImpls = PolymodScriptClassMacro.listHScriptedClasses();
    }
    return _hscriptedClassesImpls;
  }

  static var _hscriptedClassesImpls:Array<String> = null;

  /**
   * Define a list of all the abstracts we have available at compile time,
   * and map them to internal implementation classes.
   * We use this to access the functions of these abstracts.
   */
  public static var abstractClassImpls(get, never):Map<String, PolymodStaticAbstractReference>;

  static var _abstractClassImpls:Map<String, PolymodStaticAbstractReference> = null;

  static function get_abstractClassImpls():Map<String, PolymodStaticAbstractReference>
  {
    if (_abstractClassImpls == null)
    {
      _abstractClassImpls = new Map<String, PolymodStaticAbstractReference>();

      var baseAbstractClassImpls:Map<String,
        {
          cls:Class<Dynamic>,
          polymodCls:Null<Class<Dynamic>>,
        }> = PolymodScriptClassMacro.listAbstractImpls();

      for (key => value in baseAbstractClassImpls)
      {
        if (value == null) continue;

        _abstractClassImpls.set(key, new PolymodStaticAbstractReference(key, value.cls, value.polymodCls));
      }
    }

    return _abstractClassImpls;
  }

  static var _baseInterfaceClasses:Array<String> = null;

  /**
   * The list of source code base interfaces classes.
   * Automatically populated at compile time.
   */
  public static var baseInterfaceClasses(get, never):Array<String>;

  static function get_baseInterfaceClasses():Array<String>
  {
    if (_baseInterfaceClasses == null)
    {
      _baseInterfaceClasses = new Array<String>();
      for (key in PolymodScriptClassMacro.listInterfaceImpls().keys())
      {
        _baseInterfaceClasses.push(key);
      }
    }
    return _baseInterfaceClasses;
  }


  static var _interfaceImpls:Map<String, PolymodStaticInterfaceReference> = null;

  /**
   * A list of static references for all interface classes available at runtime.
   */
  public static var interfaceImpls(get, never):Map<String, PolymodStaticInterfaceReference>;

  static function get_interfaceImpls():Map<String, PolymodStaticInterfaceReference>
  {
    if (_interfaceImpls == null)
    {
      _interfaceImpls = new Map<String, PolymodStaticInterfaceReference>();

      for (key in baseInterfaceClasses)
      {
        _interfaceImpls.set(key, PolymodStaticInterfaceReference.tryBuild(key));
      }
    }
    return _interfaceImpls;
  }

  /**
   * Define a list of `typeName -> Class` which provides a reference to each typedef,
   * since typedefs can't be normally resolved at runtime.
   */
  @:deprecated('Use classTypedefs or enumTypedefs instead.')
  public static var typedefs(get, never):Map<String, Class<Dynamic>>;

  static inline function get_typedefs():Map<String, Class<Dynamic>>
  {
    return classTypedefs;
  }

  /**
   * Define a list of `typeName -> Class` which provides a reference to each typedef,
   * since typedefs can't be normally resolved at runtime.
   */
  public static var classTypedefs(get, never):Map<String, Class<Dynamic>>;

  static var _classTypedefs:Null<Map<String, Class<Dynamic>>> = null;

  static function get_classTypedefs():Map<String, Class<Dynamic>>
  {
    if (_classTypedefs == null)
    {
      _classTypedefs = new Map<String, Class<Dynamic>>();

      var baseTypedefs:Map<String, Class<Dynamic>> = PolymodScriptClassMacro.listClassTypedefs();

      for (key => value in baseTypedefs)
      {
        if (value != null)
        {
          var clsName:String = Type.getClassName(value);
          if (importOverrides.exists(clsName))
          {
            value = importOverrides.get(clsName) ?? continue;
          }
          _classTypedefs.set(key, value);
        }
      }
    }

    return _classTypedefs;
  }

  /**
   * Define a list of `typeName -> Enum` which provides a reference to each typedef,
   * since typedefs can't be normally resolved at runtime.
   */
  public static var enumTypedefs(get, never):Map<String, Enum<Dynamic>>;

  static var _enumTypedefs:Null<Map<String, Enum<Dynamic>>> = null;

  static function get_enumTypedefs():Map<String, Enum<Dynamic>>
  {
    if (_enumTypedefs == null)
    {
      _enumTypedefs = new Map<String, Enum<Dynamic>>();

      var baseTypedefs:Map<String, Enum<Dynamic>> = PolymodScriptClassMacro.listEnumTypedefs();

      for (key => value in baseTypedefs)
      {
        _enumTypedefs.set(key, value);
      }
    }

    return _enumTypedefs;
  }

  static var _baseClassesByPackage:Map<String, Array<String>>;

  /**
   * Defines a list of classes that each package contains.
   * Compiled at runtime through a macro to then be stored here.
   */
  public static var baseClassesByPackage(get, never):Map<String, Array<String>>;

  static function get_baseClassesByPackage():Map<String, Array<String>>
  {
    if (_baseClassesByPackage == null)
    {
      _baseClassesByPackage = new Map<String, Array<String>>();
      for (pkg => cls in PolymodScriptClassMacro.listPackagesList())
      {
        _baseClassesByPackage.set(pkg, cls);
      }
    }
    return _baseClassesByPackage;
  }

  static var _scriptClassesByPackage:Map<String, Array<String>>;

  /**
   * Defines a list of scripted classes that each package contains.
   * Reset everytime scripts are re-registered.
   */
  public static var scriptClassesByPackage(get, never):Map<String, Array<String>>;

  static function get_scriptClassesByPackage():Map<String, Array<String>>
  {
    if (_scriptClassesByPackage == null)
    {
      _scriptClassesByPackage = new Map<String, Array<String>>();

      // Arrange a list of module types to all validate imports with.
      var scriptedTypes:Array<ModuleType> = [for (cls in Interp._scriptClassDescriptors) cls];
      scriptedTypes = scriptedTypes.concat([for (inter in Interp._scriptInterfaceDescriptors) inter]);
      scriptedTypes = scriptedTypes.concat([for (enm in Interp._scriptEnumDescriptors) enm]);

      for (moduleType in scriptedTypes)
      {
        if (moduleType.pkg == null || moduleType.pkg.length == 0) continue;

        var pack:String = moduleType.pkg.join('.');
        var list:Array<String> = _scriptClassesByPackage.get(pack) ?? [];
        var fullPath:String = Util.getFullyQualifiedName(moduleType);

        if (!list.contains(fullPath)) list.push(fullPath);

        _scriptClassesByPackage.set(pack, list);
      }
    }
    return _scriptClassesByPackage;
  }

  static var _classesExtendingInterfaces:Map<String, Array<String>>;

  /**
   * Defines the list of classes that extend what interfaces.
   * Used for when we want to use `Std.isOfType` to check if a class implements an interface.
   * @return Map<String, Array<String>>
   */
  public static var classesExtendingInterfaces(get, never):Map<String, Array<String>>;

  static function get_classesExtendingInterfaces():Map<String, Array<String>>
  {
    if (_classesExtendingInterfaces == null)
    {
      _classesExtendingInterfaces = PolymodScriptClassMacro.listClassesExtendingInterfaces();

      // Append for scripted interfaces as well.
      @:privateAccess
      for (key => decl in Interp._scriptClassDescriptors)
      {
        var interfaceExtends:Array<String> = [];

        // Append any interfaces from within superclasses.
        if (decl.extend != null)
        {
          var extendClsName:String = Printer.printType(decl.extend);
          var fullClsName:String = decl.imports.get(extendClsName)?.fullPath ?? extendClsName;

          var clsInterfaces:Array<String> = _classesExtendingInterfaces.get(fullClsName) ?? [];
          interfaceExtends = interfaceExtends.concat(clsInterfaces);
        }

        for (extend in decl.implement)
        {
          var extendName:String = Printer.printType(extend);
          if (extendName.indexOf('<') != -1)
            extendName = extendName.split('<')[0];

          var interfaceName:String = decl.imports.get(extendName)?.fullPath ?? extendName;

          // Retrieve the interface reference first. A cache will be used if found.
          var ref:PolymodStaticInterfaceReference = PolymodStaticInterfaceReference.tryBuild(interfaceName);
          if (ref != null)
          {
            if (!interfaceExtends.contains(ref.id))
              interfaceExtends.push(ref.id);

            for (int in ref.superInterfaces)
            {
              if (!interfaceExtends.contains(int))
                interfaceExtends.push(int);
            }
          }
        }
        _classesExtendingInterfaces.set(key, interfaceExtends);
      }
    }

    return _classesExtendingInterfaces;
  }

  /**
   * Defines the list of static extension fields.
   * Used for when we need to infer them by type.
   * @return Map<String, Map<String, StaticExtensionField>>
   */
  public static var staticExtensionFields(get, never):Map<String, Map<String, StaticExtensionField>>;

  static var _staticExtensionFields:Map<String, Map<String, StaticExtensionField>>;

  static function get_staticExtensionFields():Map<String, Map<String, StaticExtensionField>>
  {
    if (_staticExtensionFields == null)
    {
      _staticExtensionFields = [];

      for (clsName => usingFields in PolymodScriptClassMacro.listStaticExtensionClasses())
      {
        var cls:Null<Class<Dynamic>> = null;
        if (importOverrides.exists(clsName))
          cls = importOverrides.get(clsName);
        else
          cls = Type.resolveClass(clsName);
        if (cls == null) continue;

        var entries:Map<String, StaticExtensionField> = [];
        var noUsingFields:Array<String> = PolymodFinalMacro.getNoUsingFields(clsName);
        for (entry in usingFields)
        {
          if (blacklistedStaticFields.get(cls)?.contains(entry.name) || noUsingFields.contains(entry.name)) continue;

          var clsField:Dynamic = Reflect.getProperty(cls, entry.name);
          if (clsField == null || !Reflect.isFunction(clsField)) continue;

          var firstArgType:Any = null;
          if (entry.signatureTypeName != null)
          {
            firstArgType ??= Type.resolveClass(entry.signatureTypeName);
            firstArgType ??= Type.resolveEnum(entry.signatureTypeName);
          }

          entries.set(entry.name, {
            sourceClassName: clsName,
            signatureType: firstArgType,
            invoker: (params:Array<Dynamic>) ->
            {
              return Reflect.callMethod(cls, clsField, params);
            }
          });
          _staticExtensionFields.set(clsName, entries);
        }
      }
    }

    return _staticExtensionFields;
  }

  /**
   * Register a scripted class by retrieving the script from the given path.
   *
   * @return `true` if the script was registered successfully, otherwise `false`.
   */
  static function registerScriptClassByPath(path:String):Bool
  {
    var scriptBody = Polymod.assetLibrary.getText(path);
    if (scriptBody == null)
    {
      Polymod.error(SCRIPT_PARSE_FAILED, 'Error while loading script "${path}", could not retrieve script contents!', SCRIPT_RUNTIME);
      return false;
    }
    try
    {
      registerScriptClassByString(scriptBody, path);
      return true;
    }
    catch (err:Expr.Error)
    {
      var errLine:String = #if hscriptPos '${err.line}' #else '#???' #end;
      #if hscriptPos
      switch (err.e)
      #else
      switch (err)
      #end
      {
        case EUnexpected(s):
          Polymod.error(SCRIPT_PARSE_FAILED,
            'Error while parsing function ${path}#${errLine}: EUnexpected' + '\n' + 'Unexpected token "${s}", is there invalid syntax on this line?',
            SCRIPT_RUNTIME);
          return false;
        case EClassUnresolvedSuperclass(cls, reason):
          Polymod.error(SCRIPT_PARSE_FAILED,
            'Error while parsing class ${path}#${errLine}: EClassUnresolvedSuperclass' + '\n' + 'Unresolved superclass "${cls}", ${reason}', SCRIPT_RUNTIME);
          return false;
        case EInvalidAccessorCombination(accessors):
          Polymod.error(
            SCRIPT_PARSE_FAILED,
            'Error while parsing function ${path}#${errLine}: EInvalidAccessorCombination' + '\n' + 'Invalid modifier combination: ${accessors.join(' + ')}', SCRIPT_RUNTIME);
            return false;
        default:
          Polymod.error(SCRIPT_PARSE_FAILED, 'Error while parsing script ${path}#${errLine}: ' + '\n' + 'An unknown error occurred: ${err}', SCRIPT_RUNTIME);
          return false;
      }
    }
    catch (err:Dynamic)
    {
      Polymod.error(SCRIPT_PARSE_FAILED, 'Error while parsing script ${path}:\n${err}', SCRIPT_RUNTIME);
      return false;
    }
  }

  #if lime
  static function registerScriptClassByPathAsync(path:String):lime.app.Future<Bool>
  {
    var promise = new lime.app.Promise<Bool>();

    if (!Polymod.assetLibrary.exists(path))
    {
      Polymod.error(SCRIPT_PARSE_FAILED, 'Error while loading script "${path}", could not retrieve contents of non-existent script!', SCRIPT_RUNTIME);
      return null;
    }

    Polymod.assetLibrary.loadText(path).onComplete((text) -> {
      try
      {
        registerScriptClassByString(text, path);
      }
      catch (err:Expr.Error)
      {
        var errLine:String = #if hscriptPos '${err.line}' #else "#???" #end;
        #if hscriptPos
        switch (err.e)
        #else
        switch (err)
        #end
        {
          case EUnexpected(s):
            Polymod.error(SCRIPT_PARSE_FAILED,
              'Error while parsing script ${path}#${errLine}: EUnexpected' + '\n' +
              'Unexpected error: Unexpected token "${s}", is there invalid syntax on this line?',
              SCRIPT_RUNTIME);
          default:
            Polymod.error(SCRIPT_PARSE_FAILED, 'Error while parsing script ${path}#${errLine}: ' + '\n' + 'An unknown error occurred: ${err}', SCRIPT_RUNTIME);
        }
        promise.error(err);
        return;
      }
      catch (err:Dynamic)
      {
        Polymod.error(SCRIPT_PARSE_FAILED, 'Error while parsing script ${path}:\n${err}', SCRIPT_RUNTIME);
        promise.error(err);
        return;
       }

      // ALWAYS complete if an error isn't thrown.
      promise.complete(true);
    }).onError((err) -> {
      if (err == '404')
      {
        Polymod.error(SCRIPT_PARSE_FAILED, 'Error while loading script "${path}", could not retrieve script contents (404 error)!', SCRIPT_RUNTIME);
      }
      else
      {
        Polymod.error(SCRIPT_PARSE_FAILED, 'Error while parsing script ${path}: ' + '\n' + 'An unknown error occurred: ${err}', SCRIPT_RUNTIME);
      }
      promise.error(err);
    });
    // Await the promise
    return promise.future;
  }
  #end

  /**
   * Returns a list of all registered classes.
   * @return Array<String>
   */
  public static function listScriptClasses():Array<String>
  {
    var result = [];
    @:privateAccess
    for (key => _value in Interp._scriptClassDescriptors)
    {
      result.push(key);
    }
    return result;
  }

  /**
   * Clears all parsed scripted class descriptors.
   * You can call `Polymod.registerAllScriptClasses()` to re-register them later.
   */
  public static function clearScriptedClasses():Void
  {
    scriptInterp.clearScriptClassDescriptors();

    blacklistedScriptClasses = [];
    blacklistedScriptClassStaticFields.clear();
    blacklistedScriptClassInstanceFields.clear();
  }

  /**
   * Returns a list of all registered classes which extend the class specified by the given name.
   * @return Array<String>
   */
  public static function listScriptClassesExtending(clsPath:String):Array<String>
  {
    var result = [];

    #if POLYMOD_CPPIA
    // Do CPPIA first!
    for (key in PolymodCppiaClassReference.listCppiaClassesExtending(clsPath))
    {
      result.push(key);
    }
    #end

    @:privateAccess
    for (key => value in Interp._scriptClassDescriptors)
    {
      if (result.indexOf(key) != -1) continue;

      var superClasses = getSuperClasses(value);
      if (superClasses.indexOf(clsPath) != -1)
      {
        result.push(key);
      }
    }
    return result;
  }

  /**
   * Returns a list of all registered classes which extend the specified class.
       * @param cls Any Class which you expect scripted classes to be extending.
   * @return Array<String>
   */
  static function listScriptClassesExtendingClass(cls:Class<Dynamic>):Array<String>
  {
    return listScriptClassesExtending(Type.getClassName(cls));
  }

  static function getSuperClasses(classDecl:ClassDecl):Array<String>
  {
    if (classDecl == null || classDecl.extend == null)
    {
      // No superclasses.
      return [];
    }

    // Get the super class name.
    var fullSuperClsName = Printer.printType(classDecl.extend);
    var baseSuperClsName = switch (classDecl.extend)
    {
      case CTPath(pth, params):
        pth[pth.length - 1];
      default:
        fullSuperClsName;
    };

    // Check if the superclass is a scripted class.
    var classDescriptor:ClassDecl = Interp.findScriptClassDescriptor(fullSuperClsName);

    if (classDescriptor != null)
    {
      var result = [fullSuperClsName];

      // Parse the parent scripted class.
      return result.concat(getSuperClasses(classDescriptor));
    }
    else
    {
      var superCls:Dynamic = null;

      if (classDecl.imports.exists(baseSuperClsName))
      {
        var importedClass:ClassImport = classDecl.imports.get(baseSuperClsName);
        if (importedClass != null && importedClass.cls == null)
        {
          // importedClass was defined but `cls` was null. This class must have been blacklisted.
          var clsName = classDecl.pkg != null ? '${classDecl.pkg.join('.')}.${classDecl.name}' : classDecl.name;
          Polymod.error(SCRIPT_PARSE_FAILED,
            'Could not parse superclass "${baseSuperClsName}" of scripted class "${clsName}". The superclass may be blacklisted.', SCRIPT_RUNTIME);
          return [];
        }
        else if (importedClass != null)
        {
          superCls = importedClass.cls;
        }
      }
      else
      {
        // Try to resolve superCls class through the path
        var resolvedClass = importOverrides.get(fullSuperClsName) ?? classTypedefs.get(fullSuperClsName) ?? Type.resolveClass(fullSuperClsName);

        var resolvedClassName = resolvedClass != null ? Type.getClassName(resolvedClass) : '';

        if (#if POLYMOD_WHITE_LIST (#if POLYMOD_CPPIA PolymodCppiaClassReference.hasCppiaClass(resolvedClassName) || #end
          !importWhitelist.contains(resolvedClassName)) || #end (importOverrides.exists(resolvedClassName) && importOverrides.get(resolvedClassName) == null))
        {
          resolvedClass = null;
        }

        superCls = resolvedClass;
      }

      // Check if the superclass was resolved.
      if (superCls != null)
      {
        var result = [];
        // The superclass is a native class.
        while (superCls != null)
        {
          // Recursively add this class's superclasses.
          if (Std.isOfType(superCls, PolymodScriptClass)) result.push(superCls.fullyQualifiedName);
          else
            result.push(Type.getClassName(superCls));

          // This returns null when the class has no superclass.
          if (Std.isOfType(superCls, PolymodScriptClass)) superCls = superCls.superClass;
          else
            superCls = Type.getSuperClass(superCls);
        }
        return result;
      }
      else
      {
        // The superclass is not a scripted class or native class. Probably doesn't exist, throw an error.
        var clsName = classDecl.pkg != null ? '${classDecl.pkg.join('.')}.${classDecl.name}' : classDecl.name;
        Polymod.error(SCRIPT_PARSE_FAILED, 'Could not parse superclass "$fullSuperClsName" of scripted class "${clsName}". Did you forget to import it?',
          SCRIPT_RUNTIME);
        return [];
      }
    }
  }

  public static function callScriptClassStaticFunction(clsName:String, funcName:String, args:Array<Dynamic> = null, rethrow:Bool = false):Dynamic
  {
    return scriptInterp.callScriptClassStaticFunction(clsName, funcName, args, rethrow);
  }

  public static function hasScriptClassStaticField(clsName:String, funcName:String):Bool
  {
    return scriptInterp.hasScriptClassStaticField(clsName, funcName);
  }

  public static function hasScriptClassStaticFunction(clsName:String, funcName:String):Bool
  {
    return scriptInterp.hasScriptClassStaticFunction(clsName, funcName);
  }

  public static function getScriptClassStaticFields(clsName:String):Array<String>
  {
    return scriptInterp.getScriptClassStaticFields(clsName);
  }

  public static function getScriptClassStaticField(clsName:String, fieldName:String, bypassAccessor:Bool = false):Dynamic
  {
    return scriptInterp.getScriptClassStaticField(clsName, fieldName, bypassAccessor);
  }

  public static function setScriptClassStaticField(clsName:String, fieldName:String, fieldValue:Dynamic, bypassAccessor:Bool = false):Dynamic
  {
    return scriptInterp.setScriptClassStaticField(clsName, fieldName, fieldValue, bypassAccessor);
  }

  public static function reloadPersistentStaticFields():Void
  {
    scriptInterp.reloadPersistentStaticFields();
  }

  // Override version of Std.isOfType so we're able to test for scripted classes.
  public static function isOfType(v:Dynamic, t:Dynamic):Bool
  {
    if (v == null || t == null) return false;

    if (t is PolymodEnum)
    {
      if (v is PolymodEnum.PolymodEnumValue)
      {
        return v.parentEnum.getFullName() == t.getFullName();
      }
      return false;
    }

    var typeClassDecl:ClassDecl = null;
    var typeInterface:PolymodStaticInterfaceReference = null;
    var typeFullName:String = '';

    if (t is PolymodStaticInterfaceReference)
    {
      var ref = cast(t, PolymodStaticInterfaceReference);
      typeInterface = ref;
      typeFullName = typeInterface.id; // `id` is always the full package name for an interface.
    }
    else if (t is PolymodStaticClassReference)
    {
      var o = cast(t, PolymodStaticClassReference);
      typeClassDecl = o.cls;
      typeFullName = Util.getFullyQualifiedName(typeClassDecl);
    }
    else
    {
      typeFullName = Util.getTypeNameOf(t);
    }

    // Check again for a class descriptor just in case.
    // We check for the full package name in case the scripted class was packaged.
    if (typeClassDecl == null && typeInterface == null)
    {
      var typeNameSplit:Array<String> = typeFullName.split('.');
      var typeName:String = typeNameSplit.length < 1 ? typeFullName : typeNameSplit[typeNameSplit.length - 1];

      typeClassDecl = Interp.findScriptClassDescriptor(typeFullName) ?? Interp.findScriptClassDescriptor(typeName) ?? null;
      if (typeClassDecl != null)
      {
        // Re-assign full package.
        typeFullName = Util.getFullyQualifiedName(typeClassDecl);
      }
    }

    // `v` can be a PolymodScriptClass if you call `this` from a scripted class.
    if (v._asc != null || v is PolymodScriptClass)
    {
      var proxy:PolymodAbstractScriptClass = switch (v)
      {
        case (_._asc != null) => true: v._asc;
        default: cast v;
      }
      var fullClassName:String = proxy.fullyQualifiedName;
      if (typeInterface != null)
      {
        // This scripted class does not extend an interface.
        if (!classesExtendingInterfaces.exists(fullClassName))
          return false;

        // Check for whether the interface exists in the extends list.
        var interfaceList:Array<String> = classesExtendingInterfaces.get(fullClassName);
        return interfaceList.contains(typeFullName);
      }
      else
      {
        var allPackages:Array<String> = [fullClassName].concat(getSuperClasses(proxy._c));

        // Check whether the base class or any super classes are the same type as the type class.
        return allPackages.indexOf(typeFullName) != -1;
      }
    }

    // This interface reference is from a source code class.
    if (typeInterface != null && typeInterface.interfaceDecl == null)
    {
      var clsName:String = Util.getTypeNameOf(v);

      // Check for whether the interface exists in the extends list.
      var interfaceList:Array<String> = classesExtendingInterfaces.get(clsName);
      if (interfaceList != null && interfaceList.contains(typeFullName)) return true;

      var interfaceCls:Class<Dynamic> = Type.resolveClass(typeFullName);
      return interfaceCls != null && #if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (v, interfaceCls);
    }

    // If we're on this line then it means `v` isn't a scripted class and `t` is instead.
    // We can safely return false since source classes won't be able to extend scripted classes anyway.
    if (typeClassDecl != null)
    {
      return false;
    }

    // Fallback to using the regular Std.isOfType
    return #if (haxe_ver >= 4.2) Std.isOfType #else Std.is #end (v, t);
  }


  /**
   * INSTANCE METHODS
   */
  public function new(c:ClassDecl, args:Array<Dynamic>)
  {
    var targetClass:Class<Dynamic> = null;
    switch (c.extend)
    {
      case CTPath(pth, params):
        var clsPath = pth.join('.');
        var clsName = pth[pth.length - 1];

        if (Interp.findScriptClassDescriptor(clsPath) != null)
        {
          targetClass = null;
        }
        #if POLYMOD_CPPIA
        else if (PolymodCppiaClassReference.hasCppiaClass(clsPath))
        {
          if (!PolymodCppiaClassReference.isExtendableCppiaClass(clsPath))
          {
            Polymod.error(SCRIPT_PARSE_FAILED,
              'Cannot extend compiled class ("${Util.getFullyQualifiedName(c)}" tried extending "$clsPath"). Mark it with @:hscriptExtendable and rebuild the compiled script.',
              SCRIPT_RUNTIME);
            return;
          }

          targetClass = PolymodCppiaClassReference.getCppiaClass(clsPath);
        }
        #end
        else if (c.imports.exists(clsName))
        {
          var importedClass:ClassImport = c.imports.get(clsName);
          if (importedClass != null && importedClass.cls != null)
          {
            if (untyped !importedClass.cls._isHScriptedClass)
            {
              Polymod.error(SCRIPT_PARSE_FAILED, 'Cannot extend non-scriptable class ("${Util.getFullyQualifiedName(c)}" tried extending "${pth.join('.')}").',
                SCRIPT_RUNTIME);
              return;
            }
            else
            {
              targetClass = importedClass.cls;
            }
          }
          else if (importedClass != null && importedClass.cls == null)
          {
            Polymod.error(SCRIPT_PARSE_FAILED, 'Could not determine target class for "${pth.join('.')}" (blacklisted type?)', SCRIPT_RUNTIME);
          }
          else
          {
            Polymod.error(SCRIPT_PARSE_FAILED, 'Could not determine target class for "${pth.join('.')}" (unregistered type?)', SCRIPT_RUNTIME);
          }
        }
        else
        {
          // Try to resolve the target class through the path
          targetClass = importOverrides.get(clsPath) ?? classTypedefs.get(clsPath) ?? Type.resolveClass(clsPath);
          var targetClassName = targetClass != null ? Type.getClassName(targetClass) : '';
          if (targetClass == null || interfaceImpls.exists(clsPath))
          {
            targetClass = null;
            Polymod.error(SCRIPT_PARSE_FAILED, 'Could not determine target class for "${pth.join('.')}" (unregistered type?)', SCRIPT_RUNTIME);
          }
          else if (#if POLYMOD_WHITE_LIST !importWhitelist.contains(targetClassName) || #end (importOverrides.exists(targetClassName) && importOverrides.get(targetClassName) == null))
          {
            targetClass = null;
            Polymod.error(SCRIPT_PARSE_FAILED, 'Could not determine target class for "${pth.join('.')}" (blacklisted type?)', SCRIPT_RUNTIME);
          }
        }
      default:
        if (c.extend != null)
        {
          Polymod.error(SCRIPT_PARSE_FAILED, 'Could not determine target class for "${c.extend}" (unknown type?)', SCRIPT_RUNTIME);
        }
    }
    _interp = new Interp(targetClass, this);
    _c = c;

    validateInterfaces();
    _interp.validateClassMetadata();
    buildCaches();

    // Instantiate the super class first.
    // Calling the constructor will be handled later.
    if (_c.extend != null)
    {
      createSuperClass();
    }
  }

  public function callConstructor(?args:Array<Dynamic>):Void
  {
    var ctorField = findField("new");
    if (ctorField != null)
    {
      // The superclass constructor will be called inside of here.
      callFunction("new", args);
      if (_c.extend != null && !_superConstructorCalled)
      {
        _interp.error(EClassSuperNotCalled);
      }
    }
    else if (_c.extend != null)
    {
      _superConstructorCalled = true;

      // This class doesn't have a custom constructor, so we use the superclasses constructor.
      if (Std.isOfType(superClass, PolymodScriptClass))
      {
        superClass.callConstructor(args);
      }
      else
      {
        // Create the native super class since we don't have a custom constructor
        createSuperClass(args);
      }
    }
    _constructorArgs = args;

    validateClassFields();
  }

  var _superConstructorCalled:Bool = false;
  var __superClassFieldList:Array<String> = null;

  public function superHasField(name:String):Bool
  {
    if (superClass == null) return false;
    // Reflect.hasField(this, name) is REALLY expensive so we use a cache.
    if (__superClassFieldList == null)
    {
      __superClassFieldList = [];

      // getAllFields() recursively collects all scripted and native fields across the superclass chain
      if (Std.isOfType(superClass, PolymodScriptClass))
      {
        var superScript:PolymodScriptClass = cast superClass;
        __superClassFieldList = superScript.getAllFields();
      }
      else
      {
        __superClassFieldList = __superClassFieldList.concat(Reflect.fields(superClass));
        __superClassFieldList = __superClassFieldList.concat(Type.getInstanceFields(Type.getClass(superClass)));
      }
    }
    return __superClassFieldList.indexOf(name) != -1;
  }

  public function hasField(field:String, scriptedOnly:Bool = false):Bool
  {
    var fieldList = scriptedOnly ? getScriptedFields() : getAllFields();
    return fieldList.contains(field);
  }

  var __allFieldList:Array<String> = null;

  public function getAllFields(useCache:Bool = true):Array<String>
  {
    // Do not cache before super() runs, as superClass is not initialized yet and would omit inherited fields.
    if (_c?.extend != null && !_superConstructorCalled) useCache = false;

    if (useCache && __allFieldList != null)
    {
      return __allFieldList;
    }

    var result:Array<String> = [];

    if (superClass != null)
    {
      if (Std.isOfType(superClass, PolymodScriptClass))
      {
        var superScript:PolymodScriptClass = cast superClass;
        for (field in superScript.getAllFields(useCache))
        {
          if (!result.contains(field)) result.push(field);
        }
      }
      else
      {
        @:privateAccess
        for (f in PolymodAbstractScriptClass.retrieveClassObjectFields(superClass))
        {
          if (!result.contains(f)) result.push(f);
        }
      }
    }

    result = getScriptedFields(useCache).concat(result);

    if (useCache)
    {
      __allFieldList = result;
      return __allFieldList;
    }

    return result;
  }

  var __allScriptFields:Array<String> = null;

  public function getScriptedFields(useCache:Bool = true):Array<String>
  {
    if (useCache && __allScriptFields != null)
    {
      return __allScriptFields;
    }

    var result:Array<String> = ["superClass", "createSuperClass", "findFunction", "callFunction"];

    if (_cachedFieldDecls != null)
    {
      for (key in _cachedFieldDecls.keys())
      {
        if (!result.contains(key)) result.push(key);
      }
    }
    else if (_c != null && _c.fields != null)
    {
      for (f in _c.fields)
      {
        if (!result.contains(f.name)) result.push(f.name);
      }
    }

    if (superClass != null)
    {
      if (Std.isOfType(superClass, PolymodScriptClass))
      {
        var superScript:PolymodScriptClass = cast superClass;
        for (field in superScript.getScriptedFields(useCache))
        {
          if (!result.contains(field)) result.push(field);
        }
      }
    }

    if (useCache)
    {
      __allScriptFields = result;
      return __allScriptFields;
    }

    return result;
  }

  public function getConstructorArgs():Array<Dynamic>
  {
    return _constructorArgs;
  }

  private function createSuperClass(args:Array<Dynamic> = null)
  {
    args ??= [];

    var fullExtendString = Printer.printType(_c.extend);

    // Build an unqualified path too.
    var fullExtendPath:String = _c.imports.get(fullExtendString)?.fullPath ?? fullExtendString;
    var fullExtendStringParts = fullExtendString.split('.');
    var extendString = fullExtendStringParts[fullExtendStringParts.length - 1];

    var classDescriptor = Interp.findScriptClassDescriptor(fullExtendPath);
    if (classDescriptor != null)
    {
      var ref:PolymodStaticClassReference = PolymodStaticClassReference.tryBuild(fullExtendPath);

      var clsInstance = ref.instantiate(args, false);
      if (clsInstance != null)
      {
        if (Std.isOfType(clsInstance, PolymodScriptClass))
          superClass = clsInstance;

        // Set the top ASC to this class.
        // This'll be recursive to other classes for if the superclass extends something else.
        superClass.topASC = this;
      }
      else
      {
        superClass = null;
      }
    }
    else
    {
      // We'll wait for the super constructor for it to be called.
      if (!_superConstructorCalled)
        return;

      var clsToCreate:Class<Dynamic> = null;

      #if POLYMOD_CPPIA
      if (PolymodCppiaClassReference.hasCppiaClass(fullExtendString))
      {
        clsToCreate = PolymodCppiaClassReference.getCppiaClass(fullExtendString);

        if (clsToCreate == null)
        {
          _interp.error(EClassUnresolvedSuperclass(fullExtendString, 'no loaded compiled script provides it'));
        }
      }
      else
      #end
      if (_c.imports.exists(extendString))
      {
        clsToCreate = _c.imports.get(extendString).cls;

        if (clsToCreate == null)
        {
          _interp.error(EClassUnresolvedSuperclass(extendString, 'target class blacklisted'));
        }
      }
      else
      {
        clsToCreate = _interp.resolveDottedPath(fullExtendPath);
      }
      superClass = Type.createInstance(clsToCreate, args);

      // Set the asc field to be the most topASC class.
      // This is because native class functions call asc script functions from top to bottom.
      Reflect.setField(superClass, '_asc', getMostTopASC());
    }
  }

  private function validateClassFields():Void
  {
    if (superClass == null) return;
    for (f in _c.fields)
    {
      switch (f.kind)
      {
        case KVar(v):
          if (superHasField(f.name))
          {
            // Throw an error if the script class has an instance field with the same name as one from the super class.
            throw 'Redefinition of variable "${f.name}" from superclass not allowed.';
          }
        case KFunction(fn):
          // Look up the function in the superclasses.
          var func:Dynamic = findSuperFunction(f.name);

          if (superHasField(f.name) && func == null)
          {
            // Throw an error if a function redefines a superclass variable.
            throw 'Redefinition of variable "${f.name}" from superclass not allowed.';
          }

          #if POLYMOD_STRICT_SYNTAX
          if (f.access.contains(AOverride) && func == null)
          {
            // Native class constructors can not be retrieved at runtime so `findSuperFunction` does not account for them so we ignore them.
            if (f.name == 'new' && !Std.isOfType(superClass, PolymodScriptClass)) continue;

            // Throw an error if a function is declared overwritten but isn't overriding anything.
            throw 'Field ' + '"${f.name}"' + ' is declared "override"' + " but doesn't override any field.";
          }
          else if (!f.access.contains(AOverride) && func != null)
          {
            if (f.name == 'new') continue;

            var superClassPackage:String = '';
            if (superClass is PolymodScriptClass)
            {
              superClassPackage = Util.getFullyQualifiedName((cast superClass : PolymodScriptClass)._c);
            }
            else
            {
              superClassPackage = Util.getTypeNameOf(superClass);
            }

            // Throw an error if a function is overriden but doesn't have the override accessor.
            throw 'Field "' + f.name + '" should be declared with "override" since it is inherited from superclass "$superClassPackage".';
          }
          else if (f.access.contains(AOverride) && superClass == null)
          {
            // Throw an error if the override accessor is used with no super class.
            throw 'Invalid modifier: override on field "${f.name}" of class that has no parent.';
          }
          else if (fn.isdynamic && func != null)
          {
            // If it's a native Haxe function, verify if it can be dynamically overridden by testing assignment.
            if (Reflect.isFunction(func))
            {
              // Traverse up the script superclasses to find the native base class.
              var _super = superClass;
              while (Std.isOfType(_super, PolymodScriptClass))
              {
                _super = _super.superClass;
              }

              try
              {
                // Attempt to assign the function. will throw an error if the native field is not dynamic.
                Reflect.setField(_super, f.name, func);
              }
              catch (e:Dynamic)
              {
                throw 'Field "${f.name}" in superclass is not dynamic and cannot be overridden as dynamic.';
              }
            }
            else if (func.isdynamic != null && !func.isdynamic) // If it's a script FunctionDecl, check its explicit 'isdynamic' flag.
            {
              throw 'Field "${f.name}" in superclass is not dynamic and cannot be overridden as dynamic.';
            }
          }
          #end

          if (func != null && ((!Reflect.isFunction(func) && func.isfinal) || PolymodFinalMacro.getFinalsOf(superClass).contains(f.name)))
          {
            throw 'Cannot override final function "${f.name}" from superclass.';
          }

        default:
      }
    }
  }

  public static function reportError(err:Expr.Error, ?className:String, ?fnName:String):Void
  {
    var errLine:String = #if hscriptPos '${err.line}' #else "???" #end;
    var message:String = switch (#if hscriptPos err.e #else err #end)
    {
      case ECustom(msg):
        'An unknown error occurred: $msg';
      default:
        Printer.errorToString(err, false);
    }

    className ??= '???';
    fnName ??= '(anonymous)';

    Polymod.error(SCRIPT_RUNTIME_EXCEPTION, 'Error while executing function ${className}.${fnName}()#${errLine}: ' + '\n' + message, SCRIPT_RUNTIME);
  }

  public function callFunction(fnName:String, ?args:Array<Dynamic>):Null<Dynamic>
  {
    var field = findField(fnName);
    var fn = (field != null) ? findFunction(fnName) : null;

    if (fn != null)
    {
      var r:Dynamic = null;
      try
      {
        if (fn.isdynamic && _interp.functions.exists(fnName))
        {
          r = Reflect.callMethod(this, _interp.functions.get(fnName), args);
        }
        else
        {
          r = _interp.executeFunction(fn, fnName, args);
        }
      }
      catch (err:Expr.Error)
      {
        reportError(err, fullyQualifiedName, fnName);
        // A script error occurred while executing the script function.
        // Purge the function from the cache so it is not called again.
        purgeFunction(fnName);
      }
      catch (error)
      {
        var callStack:String = polymod.util.Util.fetchCallStack();

        Polymod.error(
          SCRIPT_RUNTIME_EXCEPTION,
          'An uncaught exception was thrown while calling scripted instance function "$fullyQualifiedName#$fnName()":\n$error\n$callStack',
          SCRIPT_RUNTIME
        );
        return null;
      }

      return r;
    }
    else
    {
      if (fnName == 'toString')
      {
        return toString();
      }

      var _super:Dynamic = superClass;
      while (Std.isOfType(_super, PolymodScriptClass))
      {
        if (_super.hasScriptFunction(fnName))
        {
          return _super.callFunction(fnName, args);
        }
        _super = _super.superClass;
      }

      var fn = findSuperFunction(fnName);
      if (fn == null)
      {
        Polymod.error(SCRIPT_RUNTIME_EXCEPTION,
          'Error while calling function ${fnName}(): EInvalidAccess' + '\n' +
          'Script does not have function "${fnName}"! Define it or call the correct script function or superclass function.',
          SCRIPT_RUNTIME);
        return null;
      }

      var fixedArgs = (args?.length == 0) ? args : args.map((a) -> {
        if (Std.isOfType(a, PolymodScriptClass))
        {
          return cast(a, PolymodScriptClass).superClass;
        }
        else
        {
          return a;
        }
      });

      // OVERRIDE CHANGE: Make sure to call the `scriptCallSuper` function instead of using Reflect to prevent recursion.
      return this._interp.fcall_super(this.superClass, fnName, fixedArgs);
    }
  }

  /**
   * Checks if the class has a script function with the given name.
   * This is useful for checking whether the game should simply call the superclass function directly.
   * @param name The name of the function to check.
   * @return `true` if the class has a script function with the given name, `false` otherwise.
   */
  public function hasScriptFunction(name:String):Bool
  {
    return findFunction(name) != null;
  }

  /**
   * Checks if the class has a function with the given name.
   * This checks the current script, scripted superclasses, native superclasses, or special functions.
   * @param fnName The name of the function to check.
   * @return `true` if the class has a function with the given name, `false` otherwise.
   */
  public function hasFunction(fnName:String):Bool
  {
    if (hasScriptFunction(fnName))
    {
      return true;
    }

    if (fnName == 'toString')
    {
      return true;
    }

    if (findSuperFunction(fnName) != null)
    {
      return true;
    }

    return false;
  }

  /**
   * @param name The name of the function to check on this PolymodScriptClass.
   * @return Whether the scripted function was purged due to an uncaught exception.
   */
  public function hasPurgedScriptFunction(name:String):Bool
  {
    if (hasScriptFunction(name)) {
      // The function exists and isn't purged.
      return false;
    }

    // findField() includes fields and functions, and never gets purged.
    var field = findField(name);
    if (field != null && field.kind.match(KFunction(_)))
    {
      // The function exists, but hasScriptFunction is false,
      // so it must be a function that was purged.
      return true;
    }

    return false;
  }

  private var _c:ClassDecl;
  private var _interp:Interp;
  private var _interfacesList:Map<String, PolymodStaticInterfaceReference>;

  public var superClass:Dynamic = null;
  public var topASC(default, null):Null<PolymodAbstractScriptClass>;

  /**
   * Whether we are currently inside a `@:bypassAccessor` metadata context,
   * skipping getters/setters for variables.
   */
  public var inBypassAccessor:Bool = false;

  /**
   * Whether the current access originates from the class itself, allowing
   * access to super fields with a null setter within the same class context.
   */
  public var calledFromClass:Bool = false;

  /**
   * whether only the scripted fields should be taken into account.
   * This prevents an infinite recursion on the Reflect side.
   */
  public var scriptOnly:Bool = false;

  public var fullyQualifiedName(get, null):String;

  private inline function get_fullyQualifiedName():String
  {
    return Util.getFullyQualifiedName(_c);
  }

  private function validateInterfaces():Void
  {
    if (_c.implement.length == 0) return;

    _interfacesList = new Map<String, PolymodStaticInterfaceReference>();
    for (implement in _c.implement)
    {
      var extendName:String = Printer.printType(implement);
      if (extendName.indexOf('<') != -1)
        extendName = extendName.split('<')[0];

      var interfacePath:String = _c.imports.get(extendName)?.fullPath ?? extendName;

      // Attempt to resolve the interface.
      var ref = PolymodStaticInterfaceReference.tryBuild(interfacePath);

      if (ref == null)
      {
        this._interp.error(ECustom("You can only implement an interface"));
      }
      else
      {
        // We need to check that this interface aren't already extended through a super class.
        // Else, this interface is redundant.
        var superClasses:Array<String> = getSuperClasses(_c);
        for (cls in superClasses)
        {
          if (classesExtendingInterfaces.exists(cls))
          {
            // We can assume the super interfaces are satisfied as long as this top interface is.
            if (classesExtendingInterfaces.get(cls).contains(ref.id))
            {
              continue;
            }
          }
        }

        // We retrieve the current list of super interfaces to check that we don't accidentally implement a super interface to the class.
        var currentSuperInterfaceList:Array<String> = [];
        for (inter in _interfacesList)
        {
          currentSuperInterfaceList = currentSuperInterfaceList.concat(inter.superInterfaces);
        }

        // Don't append this interface if the class already implements it.
        if (!_interfacesList.exists(ref.id) && !currentSuperInterfaceList.contains(ref.id))
        {
          _interfacesList.set(ref.id, ref);
        }
      }
    }

    var satisfiedList:Array<PolymodStaticInterfaceReference> = [];
    for (interfaceRef in _interfacesList)
    {
      var errors:Array<String> = interfaceRef.trySatisfy(_c, satisfiedList);
      if (errors.length > 0)
      {
        throw errors.join('\n');
      }
      satisfiedList.push(interfaceRef);
    }
  }

  /**
   * Retrieves the most top abstract script class of this instance.
   * @return Null<PolymodAbstractScriptClass
   */
  public function getMostTopASC():Null<PolymodAbstractScriptClass>
  {
    if (topASC == null)
      return this;

    var mostTopASC = this.topASC;
    while (mostTopASC != null)
    {
      if (mostTopASC.topASC == null)
        return mostTopASC;

      mostTopASC = mostTopASC.topASC;
    }
    return null;
  }

  /**
   * Search for a function field with the given name. Excludes variables and static functions.
   * @param name The name of the function to search for.
   * @param cacheOnly If false, scan the full list of fields.
   *                  If true, ignore uncached fields.
   * @param excludeStatic If true, exclude static fields.
   */
  private function findFunction(name:String, cacheOnly:Bool = true):Null<FunctionDecl>
  {
    if (_cachedFunctionDecls != null && _cachedFunctionDecls.exists(name))
    {
      return _cachedFunctionDecls.get(name);
    }
    if (cacheOnly) return null;

    var fn = findField(name);
    if (fn == null) return null;
    switch (fn.kind)
    {
      case KFunction(func):
        _cachedFunctionDecls.set(name, func);
        return func;
      default:
        return null;
    }
  }

  /**
   * Search for a function field on the superclass with the given name.
   */
  private function findSuperFunction(name:String):Null<Dynamic>
  {
    if (_cachedSuperFunctionDecls != null && _cachedSuperFunctionDecls.exists(name))
    {
      return _cachedSuperFunctionDecls.get(name);
    }

    var _super:Dynamic = superClass;
    while (Std.isOfType(_super, PolymodScriptClass))
    {
      var func = _super.findFunction(name);
      if (func == null)
      {
        _super = _super.superClass;
        continue;
      }

      _cachedSuperFunctionDecls.set(name, func);
      return func;
    }

    if (_super != null)
    {
      var cls = Type.getClass(_super);
      var instanceFields = cls != null ? Type.getInstanceFields(cls) : [];
      if (instanceFields.contains(name))
      {
        var func = Reflect.field(_super, name);
        if (func != null && Reflect.isFunction(func))
        {
          _cachedSuperFunctionDecls.set(name, func);
          return func;
        }
      }
    }

    return null;
  }

  /**
   * Remove a function from the cache.
   *
   * If a scripted function throws an exception that isn't caught,
   * it will be purged so it can't be invoked again until the script is reloaded.
   * This prevents broken functions from causing errors every frame and locking the game, for example.
   *
   * @param name The name of the function to remove from the cache.
   */
  private function purgeFunction(name:String):Void
  {
    if (_cachedFunctionDecls != null)
    {
      _cachedFunctionDecls.remove(name);
      _cachedFunctionCalls.remove(name);
    }
  }

  /**
   * Search for a variable field with the given name. Excludes functions and static variables.
   * @param name The name of the variable to search for.
   * @param cacheOnly If false, scan the full list of fields.
   *                  If true, ignore uncached fields.
   * @param excludeStatic If true, exclude static fields.
   */
  private function findVar(name:String, cacheOnly:Bool = false, excludeStatic:Bool = true):Null<VarDecl>
  {
    if (_cachedVarDecls != null && _cachedVarDecls.exists(name))
    {
      return _cachedVarDecls.get(name);
    }
    if (cacheOnly) return null;

    for (f in _c.fields)
    {
      if (f.name == name)
      {
        switch (f.kind)
        {
          case KVar(v):
            if (excludeStatic && f.access.contains(AStatic)) return null;
            _cachedVarDecls?.set(name, v);
            return v;
          case _:
        }
      }
    }

    return null;
  }

  /**
   * Search for a field (function OR variable) with the given name.
   * @param name The name of the field to search for.
   * @param cacheOnly If false, scan the full list of fields.
   *                  If true, ignore uncached fields.
   */
  private function findField(name:String, cacheOnly:Bool = true):Null<FieldDecl>
  {
    if (_cachedFieldDecls != null && _cachedFieldDecls.exists(name))
    {
      return _cachedFieldDecls.get(name);
    }
    if (cacheOnly) return null;

    for (f in _c.fields)
    {
      if (f.name == name)
      {
        return f;
      }
    }
    return null;
  }

  public function listFunctions():Map<String, FunctionDecl>
  {
    return _cachedFunctionDecls;
  }

  private var _constructorArgs(default, null):Array<Dynamic>;

  private var _cachedFieldDecls:Map<String, FieldDecl> = [];
  private var _cachedSuperFunctionDecls:Map<String, Dynamic> = [];
  private var _cachedFunctionDecls:Map<String, FunctionDecl> = [];
  private var _cachedFunctionCalls:Map<String, Dynamic> = [];
  private var _cachedVarDecls:Map<String, VarDecl> = [];
  private var _cachedUsingFunctions:Map<String, StaticExtensionDispatcher> = [];

  private function buildCaches()
  {
    _cachedFieldDecls.clear();
    _cachedSuperFunctionDecls.clear();
    _cachedFunctionDecls.clear();
    _cachedFunctionCalls.clear();
    _cachedVarDecls.clear();
    _cachedUsingFunctions.clear();

    buildExtensionFunctionCache(_c, _cachedUsingFunctions);

    for (f in _c.fields)
    {
      _cachedFieldDecls.set(f.name, f);
      switch (f.kind)
      {
        case KFunction(fn):
          _cachedFunctionDecls.set(f.name, fn);
          _cachedFunctionCalls.set(f.name, Reflect.makeVarArgs(function(args:Array<Dynamic>)
          {
            return callFunction(f.name, args);
          }));
        case KVar(v):
          _cachedVarDecls.set(f.name, v);
          if (v.expr != null)
          {
            var varValue = this._interp.exprWithType(v.expr, v.type);
            this._interp.variables.set(f.name, varValue);
          }
        default:
          throw 'Unknown field kind: ${f.kind}';
      }
    }
  }

  // Acts like a HScriptedClass override would but for classes not extending anything
  public function toString():String
  {
    if (hasScriptFunction('toString'))
    {
      return callFunction('toString', []);
    }
    else if (Std.isOfType(superClass, PolymodScriptClass))
    {
      var spr = cast(superClass, PolymodScriptClass);
      // We call it only if it's a script override
      if (spr.hasScriptFunction('toString'))
      {
        return spr.callFunction('toString', []);
      }
    }

    return 'PolymodScriptClass<$fullyQualifiedName>';
  }

  /**
   * Populates the given class decl with a list of using functions
   * @param clsDecl The class to populate the list from.
   * @param usingCache The cache to add to.
   */
  public static function buildExtensionFunctionCache(clsDecl:ClassDecl,
    usingCache:Map<String, StaticExtensionDispatcher>):Void
  {
    var fullClassName:String = Util.getFullyQualifiedName(clsDecl);
    if (Interp._classDeclUsingCache.exists(fullClassName))
    {
      for (field => dispatcher in Interp._classDeclUsingCache.get(fullClassName))
      {
        usingCache.set(field, dispatcher);
      }
      return;
    }

    var usingCacheList:Map<String, StaticExtensionDispatcher> = [];

    // Append using cache for any `using` keywords.
    for (u in clsDecl.usings)
    {
      appendUsingCandidates(usingCacheList, buildUsingListCache(u.fullPath));
    }

    // Append using cache for any metadata.
    for (m in clsDecl.meta)
    {
      if (m.name == ':using')
      {
        var clsMetaName:String = Printer.toString(m.params[0]);
        var cls:String = clsDecl.imports.get(clsMetaName)?.fullPath ?? clsMetaName;

        appendUsingCandidates(usingCacheList, buildUsingListCache(cls));
      }
    }

    for (field => dispatcher in usingCacheList)
    {
      usingCache.set(field, dispatcher);
    }
    Interp._classDeclUsingCache.set(fullClassName, usingCacheList);
  }

  /**
   * Appends using candidates to the target map of dispatchers.
   * @param target The map to append candidates to.
   * @param source The map containing the candidates to append.
   */
  public static function appendUsingCandidates(target:Map<String, StaticExtensionDispatcher>,
    source:Map<String, StaticExtensionField>):Void
  {
    if (source == null) return;

    for (field => extension in source)
    {
      var dispatcher:StaticExtensionDispatcher = target.get(field);
      if (dispatcher == null)
      {
        dispatcher = {
          extensions: [],
          resolutionByTypeName: [],
        };
        target.set(field, dispatcher);
      }
      dispatcher.extensions.push(extension);
    }
  }

  /**
   * Resolves a using function based on its field name and a receiver,
   * disabiguating multiple functions with the same name if possible.
   * @param usingCache The cache containing using functions.
   * @param field The field name of the using function.
   * @param receiver The receiver for the using function.
   * @return The resolved using function or `null` if not found.
   */
  public static function resolveUsingFunction(usingCache:Map<String, StaticExtensionDispatcher>,
    field:String,
    receiver:Dynamic):Null<Array<Dynamic>->Dynamic>
  {
    var dispatcher:StaticExtensionDispatcher = usingCache.get(field);
    if (dispatcher == null) return null;

    var receiverTypeKey:String = Util.getTypeNameOf(receiver);
    var invoker:Null<Array<Dynamic>->Dynamic> = dispatcher.resolutionByTypeName.get(receiverTypeKey);
    if (invoker != null) return invoker;

    // Candidates with unresolved types should be verified last.
    dispatcher.extensions.sort((a, b) -> {
      if (a.signatureType == null) return 1;
      if (b.signatureType == null) return -1;
      return 0;
    });

    var selected:Null<StaticExtensionField> = null;
    for (extension in dispatcher.extensions)
    {
      if (extension.signatureType == null)
      {
        selected = extension;

        if (dispatcher.extensions.length > 1)
        {
          Polymod.warning(
            SCRIPT_RUNTIME_EXCEPTION,
            'Unable to infer the correct function for static extension "${field}". Using the one from ${selected.sourceClassName}.',
            SCRIPT_RUNTIME
          );
        }
        break;
      }

      if (Std.isOfType(receiver, extension.signatureType))
      {
        selected = extension;
        break;
      }
    }
    invoker = selected?.invoker;
    if (selected != null && invoker == null)
    {
      Polymod.error(
        SCRIPT_RUNTIME_EXCEPTION,
        'Field for static extension "${selected.sourceClassName}.$field" found, but it is missing its invoker.',
        SCRIPT_RUNTIME
      );
      invoker = (_) -> { return null; };
    }
    dispatcher.resolutionByTypeName.set(receiverTypeKey, invoker);

    return invoker;
  }

  /**
   * Maps static functions from a 'using' class to a wrapper.
   * @param clsName The path to the class
   * @return The using functions available from that class.
   */
  public static function buildUsingListCache(clsName:String):Map<String, StaticExtensionField>
  {
    var createUsingFromNative = (cls:Class<Dynamic>) ->
    {
      if (cls == null) return null;

      var fields:Array<String> = Type.getClassFields(cls);
      if (fields.length == 0) return null;

      var usingMap:Map<String, StaticExtensionField> = [];

      var noUsingFields:Array<String> = PolymodFinalMacro.getNoUsingFieldsOf(clsName);
      var classOverrides:Map<String, {?aliasName:String, ?aliasClass:Class<Dynamic>}> = staticFieldOverrides.get(cls);

      for (clsField in fields)
      {
        var fieldOverride = classOverrides != null ? classOverrides.get(clsField) : null;
        var targetCls:Class<Dynamic> = (fieldOverride != null && fieldOverride.aliasClass != null) ? fieldOverride.aliasClass : cls;
        var targetFieldName:String = (fieldOverride != null && fieldOverride.aliasName != null) ? fieldOverride.aliasName : clsField;

        if (blacklistedStaticFields.exists(targetCls) && blacklistedStaticFields.get(targetCls).contains(targetFieldName) || noUsingFields.contains(clsField)) continue;

        var candidateData = staticExtensionFields.get(clsName)?.get(clsField);
        if (candidateData != null)
        {
          usingMap.set(clsField, candidateData);
          continue;
        }

        var field:Dynamic = Reflect.getProperty(targetCls, targetFieldName);
        if (!Reflect.isFunction(field)) continue;

        var targetSourceName:String = (targetCls != cls) ? Type.getClassName(targetCls) : clsName;

        usingMap.set(clsField, {
          sourceClassName: targetSourceName,
          signatureType: null,
          invoker: (params:Array<Dynamic>) ->
          {
            return Reflect.callMethod(targetCls, field, params);
          }
        });
      }
      return usingMap;
    }

    var createUsingFromScriptClass = (path:String) ->
    {
      var scriptDecl:ClassDecl = Interp._scriptClassDescriptors.get(path);
      var fields:Array<FieldDecl> = scriptDecl.staticFields;
      if (fields.length == 0) return null;

      var usingMap:Map<String, StaticExtensionField> = [];
      for (fld in fields)
      {
        switch (fld.kind)
        {
          case KFunction(f):
            if (f.args.length == 0 || fld.meta.exists((m) -> m.name == ':noUsing')) continue;

            usingMap.set(fld.name, {
              sourceClassName: path,
              signatureType: null,
              invoker: (params:Array<Dynamic>) ->
              {
                return callScriptClassStaticFunction(path, fld.name, params);
              }
            });

          default:
            // do nothing
        }
      }
      return usingMap;
    }

    if (Interp._scriptClassDescriptors.exists(clsName))
    {
      return createUsingFromScriptClass(clsName);
    }
    else
    {
      var cls:Class<Dynamic> = null;
      if (importOverrides.exists(clsName)) cls = importOverrides.get(clsName);
      else
        cls = Type.resolveClass(clsName);
      return createUsingFromNative(cls);
    }
  }
}

/**
 * Represents a static extension field added by an `using` import.
 * Holds its source class name, the signature type and its invoker.
 */
typedef StaticExtensionField =
{
  /**
   * The class that owns this static extension field.
   */
  var sourceClassName:String;

  /**
   * The resolved type of the first argument, which the receiver is passed to.
   * If `null`, it acts like it's `Dynamic`.
   */
  var signatureType:Null<Any>;

  /**
   * A function that calls this static extension on the source class.
   */
  var invoker:Null<Array<Dynamic>->Dynamic>;
}

/**
 * A container of static extensions resolutions.
 * This is a class to avoid overhead with dynamic field lookup, as it may be accessed frequently.
 */
#if !debug @:unreflective #end
@:structInit
class StaticExtensionDispatcher
{
  /**
   * A list of static extension functions with identical names.
   */
  public var extensions:Array<StaticExtensionField>;

  /**
   * A cache of the resolved invokers, mapped by type name.
   */
  public var resolutionByTypeName:Map<String, Array<Dynamic>->Dynamic>;
}
