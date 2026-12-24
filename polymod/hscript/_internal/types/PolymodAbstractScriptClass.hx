package polymod.hscript._internal.types;

import haxe.ds.ObjectMap;
import polymod.util.Util;
import polymod.hscript._internal.macro.PolymodFinalMacro;
import polymod.hscript._internal.types.PolymodScriptClass;
import polymod.hscript._internal.types.PolymodAbstractScriptClass;

using StringTools;

@:forward
@:access(polymod.hscript._internal.types.PolymodScriptClass)
abstract PolymodAbstractScriptClass(PolymodScriptClass) from PolymodScriptClass
{
  static final fieldsCache:ObjectMap<Dynamic, Array<String>> = new ObjectMap();

  private function resolveField(name:String, bypassAccessor:Bool = false, onlyCheckScripts:Bool = false):Dynamic
  {
    switch (name)
    {
      case "superClass":
        return this.superClass;
      case "createSuperClass":
        return this.createSuperClass;
      case "findFunction":
        return this.findFunction;
      case "callFunction":
        return this.callFunction;
      case _:
        if (this.findFunction(name) != null)
        {
          return this._cachedFunctionCalls.get(name);
        }
        else if (this.findVar(name) != null)
        {
          var v = this.findVar(name, true);

          @:privateAccess
          switch (v.get)
          {
            case "get" if (!bypassAccessor):
              final getName = 'get_$name';
              if (!this._interp._propTrack.exists(getName))
              {
                this._interp._propTrack.set(getName, true);
                var r:Dynamic = null;
                // Children may override it
                // Go from top to bottom when field searching.
                var topASC = this.getMostTopASC();
                while (topASC != null)
                {
                  if (topASC.findFunction(getName) != null)
                  {
                    r = topASC.callFunction(getName);
                    this._interp._propTrack.remove(getName);
                    return r;
                  }
                  topASC = topASC.superClass;
                }
              }
              else
              {
                // Fallback like it's a normal variable.
              }

            case "null":
              return this._interp.error(EInvalidPropGet(name));
          }

          var varValue:Dynamic = null;
          if (!this._interp.variables.exists(name))
          {
            if (v.expr != null)
            {
              varValue = this._interp.exprWithType(v.expr, v.type);
              this._interp.variables.set(name, varValue);
            }
          }
          else
          {
            varValue = this._interp.variables.get(name);
          }
          return varValue;
        }
        else if (this.superClass == null)
        {
          return this._interp.error(EInvalidAccess(name));
        }
        else if (Type.getClass(this.superClass) == null && !onlyCheckScripts)
        {
          // Anonymous structure
          if (Reflect.hasField(this.superClass, name))
          {
            return Reflect.field(this.superClass, name);
          }
          else
          {
            return this._interp.error(EInvalidAccess(name));
          }
        }
        else if (Std.isOfType(this.superClass, PolymodScriptClass))
        {
          // PolymodScriptClass
          var superScriptClass:PolymodAbstractScriptClass = cast(this.superClass, PolymodScriptClass);
          try
          {
            superScriptClass.inBypassAccessor = bypassAccessor;
            superScriptClass.scriptOnly = onlyCheckScripts;
            return superScriptClass.fieldRead(name);
          }
          catch (e:Dynamic)
          {
          }
        }
        else if (!onlyCheckScripts)
        {
          // Class object

          // Check blacklist
          var oCls:String = Util.getTypeNameOf(this.superClass);
          if (PolymodScriptClass.blacklistedInstanceFieldsOf(oCls)?.contains(name))
          {
            return this._interp.error(EBlacklistedField(name));
          }

          try
          {
            return getClassObjectField(this.superClass, name, bypassAccessor);
          }
          catch (e:String)
          {
            return this._interp.error(EInvalidAccess(name));
          }
        }
    }

    throw 'field "$name" does not exist in script class "${this.fullyQualifiedName}"${this.superClass == null ? '' : ' or super class "${Type.getClassName(Type.getClass(this.superClass))}"'}';
  }

  @:op(a.b)
  public function fieldRead(name:String):Dynamic
  {
    var bypassAccessor = this.inBypassAccessor;
    this.inBypassAccessor = false;

    var onlyCheckScripts:Bool = this.scriptOnly;
    this.scriptOnly = false;

    return resolveField(name, bypassAccessor, onlyCheckScripts);
  }

  public function fieldExists(name:String):Bool
  {
    final KNOWN_FIELDS:Array<String> = ["superClass", "createSuperClass", "findFunction", "callFunction"];
    if (KNOWN_FIELDS.contains(name)) return true;

    // Check the script.
    var onlyCheckScripts:Bool = this.scriptOnly;
    this.scriptOnly = false;

    if (this.findFunction(name) != null) return true;
    if (this.findVar(name) != null) return true;

    // Else, we have to query the superclass.

    if (this.superClass == null) return false;

    // Anonymous structure
    if (Type.getClass(this.superClass) == null && !onlyCheckScripts)
    {
      return Reflect.hasField(this.superClass, name);
    }

    // Scripts extending scripts
    if (Std.isOfType(this.superClass, PolymodScriptClass))
    {
      var superScriptClass:PolymodAbstractScriptClass = cast(this.superClass, PolymodScriptClass);
      // Yay recursion!
      superScriptClass.scriptOnly = onlyCheckScripts;
      return superScriptClass.fieldExists(name);
    }

    // Script extends a class object, use standard reflection
    if (!onlyCheckScripts && hasClassObjectField(this.superClass, name)) return true;

    return false;
  }

  @:op(a.b)
  public function fieldWrite(name:String, value:Dynamic):Null<Dynamic>
  {
    var bypassAccessor = this.inBypassAccessor;
    this.inBypassAccessor = false;

    var fromClass = this.calledFromClass;
    this.calledFromClass = false;

    var onlyInScripts:Bool = this.scriptOnly;
    this.scriptOnly = false;

    if (this.findVar(name) != null)
    {
      var decl = this.findVar(name, true);
      if (decl.isfinal && decl.expr != null) // The variable already exists and has a set value.
      {
        return this._interp.error(EInvalidFinalSet(name));
      }

      @:privateAccess
      switch (decl.set)
      {
        case "set" if (!bypassAccessor):
          final setName = 'set_$name';
          if (!this._interp._propTrack.exists(setName))
          {
            this._interp._propTrack.set(setName, true);
            var r:Dynamic = null;
            // Children may override it
            // Go from top to bottom when field searching.
            var topASC = this.getMostTopASC();
            while (topASC != null)
            {
              if (topASC.findFunction(setName) != null)
              {
                r = topASC.callFunction(setName, [value]);
                this._interp._propTrack.remove(setName);
                return r;
              }
              topASC = topASC.superClass;
            }
          }

        case "never":
          return this._interp.error(EInvalidPropSet(name));
        case "null" if (!fromClass):
          return this._interp.error(EInvalidPropSet(name));
      }

      this._interp.variables.set(name, value);
      return value;
    }
    else if (this.findFunction(name) != null)
    {
      var fnDecl = this.findFunction(name, true);

      if (fnDecl.isdynamic)
      {
        if (!Reflect.isFunction(value))
        {
          return this._interp.error(EInvalidAccess(name));
        }

        this._interp.functions.set(name, value);
        return value;
      }
      else
      {
        return this._interp.error(EInvalidAccess(name));
      }
    }
    else if (this.superClass != null && Std.isOfType(this.superClass, PolymodScriptClass))
    {
      var superScriptClass:PolymodAbstractScriptClass = cast(this.superClass, PolymodScriptClass);
      try
      {
        superScriptClass.inBypassAccessor = bypassAccessor;
        superScriptClass.calledFromClass = fromClass;
        superScriptClass.scriptOnly = onlyInScripts;
        return superScriptClass.fieldWrite(name, value);
      }
      catch (e:Dynamic)
      {
      }
    }
    else
    {
      // Class object

      // Check blacklist
      var oCls:String = Util.getTypeNameOf(this.superClass);
      if (PolymodScriptClass.blacklistedInstanceFieldsOf(oCls)?.contains(name))
      {
        return this._interp.error(EBlacklistedField(name));
      }

      try
      {
        if (!onlyInScripts && setClassObjectField(this.superClass, name, value, bypassAccessor, fromClass))
        {
          return value;
        }
      }
      catch (e:String)
      {
        if (e.contains('final'))
        {
          return this._interp.error(EInvalidFinalSet(name));
        }
        else if (e.contains('private'))
        {
          return this._interp.error(EInvalidPropSet(name));
        }
        else
        {
          return this._interp.error(EInvalidAccess(name));
        }
      }
    }

    return this._interp.error(EInvalidAccess(name));

    trace('fieldWrite() fallthrough???');
    return null;
  }

  static function retrieveClassObjectFields(o:Dynamic):Array<String>
  {
    if (Util.getTypeNameOf(o) == "Object") return [];

    if (Std.isOfType(o, Class)) return [];

    final objectCls = Type.getClass(o);
    if (objectCls == null) throw "Provided object isn't a class";

    var fields = fieldsCache.get(objectCls);
    if (fields == null)
    {
      fields = Type.getInstanceFields(objectCls);
      fieldsCache.set(objectCls, fields);
    }

    return fields;
  }

  static function retrieveClassFields(o:Class<Dynamic>):Array<String>
  {
    final className = Type.getClassName(o);
    if (className == null) throw "Provided object isn't a class";

    var fields = fieldsCache.get('Class<$className>');
    if (fields == null)
    {
      fields = Type.getClassFields(o);
      fieldsCache.set(className, fields);
    }

    return fields;
  }

  static function getClassObjectField(o:Dynamic, field:String, bypassAccessor:Bool = false):Null<Dynamic>
  {
    if (Util.getTypeNameOf(o) == "Object") return Reflect.getProperty(o, field);

    var fields = retrieveClassObjectFields(o);
    if (fields.contains(field) || fields.contains('get_$field'))
    {
      if (bypassAccessor) return Reflect.field(o, field);
      else
        return Reflect.getProperty(o, field);
    }

    throw 'No such field $field';
  }

  /**
   * Assign a field of a class object.
   * Checks for `final` and `private` variables and fails to assign to immutable fields.
   *
   * @param o The object to modify.
   * @param field The name of the field to modify.
   * @param value The value to assign to the field.
   * @param bypassAccessor Whether to bypass the set function if it exists.
   * @param calledFromClass Whether the call originates from the class itself, allowing writes to null-setter super fields.
   * @return `true` for success.
   */
  public static function setClassObjectField(o:Dynamic, field:String, value:Dynamic, bypassAccessor:Bool = false, calledFromClass:Bool = false):Bool
  {
    if (Util.getTypeNameOf(o) == "Object")
    {
      Reflect.setProperty(o, field, value);
      return true;
    }

    var finals = PolymodFinalMacro.getFinalsOf(o);
    if (finals.contains(field))
    {
      throw 'Cannot set final field $field';
    }

    var privates = PolymodFinalMacro.getPrivatePropertiesOf(o);
    if (privates.contains(field) && !calledFromClass)
    {
      throw 'Cannot set private field $field';
    }

    if (Std.isOfType(o, Class))
    {
      // Set class fields.
      var fields = retrieveClassFields(o);
      if (fields.contains(field) || fields.contains('set_$field'))
      {
        if (bypassAccessor) Reflect.setField(o, field, value);
        else
          Reflect.setProperty(o, field, value);
        return true;
      }
    }
    else
    {
      // Set instance fields.
      var fields = retrieveClassObjectFields(o);
      if (fields.contains(field) || fields.contains('set_$field'))
      {
        if (bypassAccessor) Reflect.setField(o, field, value);
        else
          Reflect.setProperty(o, field, value);
        return true;
      }
    }

    throw 'No such field $field';
  }

  static function hasClassObjectField(o:Dynamic, field:String):Bool
  {
    if (Util.getTypeNameOf(o) == "Object") return Reflect.hasField(o, field);

    var fields = retrieveClassObjectFields(o);
    if (fields.contains(field) || fields.contains('get_$field') || fields.contains('set_$field')) return true;

    return false;
  }
}
