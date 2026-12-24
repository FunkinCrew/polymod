package polymod.hscript._internal.types.reference;

import polymod.util.Util;
import polymod.hscript._internal.backend.Interp;
import polymod.hscript._internal.types.Expr;
import polymod.hscript._internal.types.PolymodAbstractScriptClass;
import polymod.hscript._internal.types.PolymodScriptClass;
import polymod.hscript._internal.types.reference.PolymodCppiaClassReference;
import polymod.hscript._internal.types.reference.PolymodStaticClassReference;

using Lambda;
using StringTools;

/**
 * A class which holds a reference to another scripted class,
 * for use in a static context. This allows for instantiation,
 * or for accessing static fields or methods.
 */
class PolymodStaticClassReference
{
  public var cls:Null<ClassDecl>;
  public var canInstantiate(get, never):Bool;

  public function get_canInstantiate():Bool
  {
    #if POLYMOD_STRICT_SYNTAX
    if (cls == null) return true;

    var ctorField = cls.fields.find((f) -> f.name == 'new');
    if (ctorField == null || ctorField.access == null) return true;
    return !ctorField.access.contains(APrivate);
    #else
    return true;
    #end
  }

  public function new(?cls:ClassDecl)
  {
    this.cls = cls;
  }

  /**
   * Build a static class reference for the given scripted class name, if it exists
   * @param clsName The name of the scripted class
   * @return The static class reference, or `null` if the scripted class doesn't exist
   */
  public static function tryBuild(clsName:String):Null<PolymodStaticClassReference>
  {
    #if POLYMOD_CPPIA
    // cppia are first always before hscript
    var cppia = PolymodCppiaClassReference.tryBuildCppia(clsName);
    if (cppia != null) return cppia;
    #end

    @:privateAccess {
      if (Interp._scriptClassDescriptors.exists(clsName) && !PolymodScriptClass.blacklistedScriptClasses.contains(clsName))
      {
        return new PolymodStaticClassReference(Interp._scriptClassDescriptors.get(clsName));
      }
      else
      {
        return null;
      }
    }
  }

  /**
   * Return an instance of this scripted class.
   * @param args The arguments to pass to the constructor
   * @param constructor Whether to immediately call the constructor after being instantiated.
   * @return The resulting instance
   */
  public function instantiate(?args:Array<Dynamic>, constructor:Bool = true):Null<Dynamic>
  {
    var asc:PolymodAbstractScriptClass = buildASC(args);

    if (asc == null)
    {
      polymod.Polymod.error(SCRIPT_RUNTIME_EXCEPTION, 'Could not construct instance of scripted class (${getFullyQualifiedName()})', SCRIPT_RUNTIME);
      return null;
    }

    var scriptedObj:Null<Dynamic> = asc.superClass;
    if (constructor)
    {
      // Any native superclasses should be instantiated by this time so we check for them.
      asc.callConstructor(args);

      scriptedObj = asc.superClass;
      while (Std.isOfType(scriptedObj, PolymodScriptClass))
      {
        scriptedObj = scriptedObj.superClass;
      }

      if (scriptedObj == null)
      {
        // We've hit a class that does not extend anything
        // The ASC will act like a scripted class for us instead.
        return asc;
      }
      else
      {
        return scriptedObj;
      }
    }
    else
    {
      if (scriptedObj != null && !Std.isOfType(scriptedObj, PolymodScriptClass))
      {
        return scriptedObj;
      }

      // Since this is being called to initialize a superclass, we can just return the asc.
      return asc;
    }
  }

  /**
   * Build a PolymodAbstractScriptClass for this class
   * @param args The arguments to pass to the constructor
   * @return The resulting PolymodAbstractScriptClass
   */
  public function buildASC(?args:Array<Dynamic>):PolymodAbstractScriptClass
  {
    return new PolymodScriptClass(cls, args);
  }

  /**
   * Call a static function of the scripted class
   * @param funcName The name of the function to call
   * @param args The arguments to pass into the function
   * @return The return value of the function
   */
  public function callFunction(funcName:String, ?args:Array<Dynamic>):Dynamic
  {
    return PolymodScriptClass.callScriptClassStaticFunction(getFullyQualifiedName(), funcName, args);
  }

  /**
   * Retrieve a static field of the scripted class
   * @param fieldName The name of the field to retrieve
   * @return The value of the field
   */
  public function getField(fieldName:String, bypassAccessor:Bool = false):Dynamic
  {
    return PolymodScriptClass.getScriptClassStaticField(getFullyQualifiedName(), fieldName, bypassAccessor);
  }

  /**
   * Assign a static field of the scripted class
   * @param fieldName The name of the field to retrieve
   * @param fieldValue The value to assign to the field
   * @return The value of the field
   */
  public function setField(fieldName:String, fieldValue:Dynamic, bypassAccessor:Bool = false):Dynamic
  {
    return PolymodScriptClass.setScriptClassStaticField(getFullyQualifiedName(), fieldName, fieldValue, bypassAccessor);
  }

  /**
   * Retrieve the fully qualified name of the scripted class, prefixed by its package
   * @return The fully qualified name
   */
  public function getFullyQualifiedName():String
  {
    return Util.getFullyQualifiedName(cls);
  }

  public function toString():String
  {
    return 'PolymodStaticClassReference(${getFullyQualifiedName()})';
  }
}
