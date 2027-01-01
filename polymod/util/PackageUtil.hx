package polymod.util;

using StringTools;

/**
 * Provides several utility functions for Haxe-packages and converting them to a given type.
 * Great to use for static extensions.
 */
class PackageUtil
{
  /**
   * Tells whether the given package is completely empty.
   * @param pack The package to tell whether it's empty.
   */
  public static inline function isEmptyPack(?pack:Array<String>):Bool
  {
    return pack == null || pack.length == 0;
  }

  /**
   * Tells whether the given fully qualified package is dotted (ends with a `.`)
   */
  public static inline function isDotted(pack:String):Bool
  {
    return pack.endsWith('.');
  }

  /**
   * Includes a `.` at the end of a fully qualified pack.
   * @param pack The fully qualifiable pack to include a dot for.
   */
  public static inline function toDotted(pack:String):String
  {
    return pack == '' ? '' : (pack += '.');
  }

  /**
   * Remove the `.` from a fully qualified pack.
   * @param pack The fully qualifiable pack to remove the dot from.
   */
  public static inline function toDotless(pack:String):String
  {
    return (!isDotted(pack)) ? pack : pack.substr(0, pack.length - 1);
  }

  /**
   * Converts the provided package list into its moduless version.
   * This can also be used for if you want to get rid of type name from a full pack to only return its general package list.
   * @param pack The package to convert.
   */
  public static inline function toModulelessPack(pack:Array<String>):Array<String>
  {
    return pack.slice(0, -1);
  }

  /**
   * Given the package list, name, converts into a qualified full package.
   * @param pack The package list to convert.
   * @param name The name of the type to convert with the package list.
   * @param moduleless Whether the package should be moduleless.
   */
  public static inline function toFullPath(name:String, ?pack:Array<String>, moduleless:Bool = false):String
  {
    return (!isEmptyPack(pack)) ? '${toFullPack(moduleless ? toModulelessPack(pack) : pack)}.$name' : name;
  }

  /**
   * Given a qualified path, convert to a list of several packages
   * @param pack The fully qualified package to convert.
   * @param moduleless Whether the package should be moduleless.
   */
  public static inline function toPack(pack:String, moduleless:Bool = false):Array<String>
  {
    return moduleless ? toModulelessPack(pack.split('.')) : pack.split('.');
  }

  /**
   * Given a fully qualified path, fetch the list of packages of said path.
   * Simply removes the type name from the list.
   * @param path The qualified path to convert into a package list.
   */
  public static inline function getPathPack(path:String):Array<String>
  {
    return toPack(path, true);
  }

  /**
   * Given the fully qualified path, return the general type name
   * @param pack The path to retrieve the name from.
   */
  public static inline function getFullPathName(?path:String):String
  {
    return getPathName(toPack(path));
  }

  /**
   * Given a list of type packages, return the general type name.
   * @param pack The list of package to retrieve the name from.
   */
  public static inline function getPathName(?path:Array<String>):String
  {
    return path[path.length - 1] ?? '';
  }

  /**
   * Given a list of type packages, return the fully qualified name of said package.
   * @param pack The list of package to convert to.
   * @param dotted Whether the package should include a `.` at the end.
   */
  public static inline function toFullPack(?pack:Array<String>):String
  {
    return isEmptyPack(pack) ? '' : pack.join('.');
  }

  /**
   * Given the fully qualified path, return the fully qualified package list.
   * @param path The fully qualified package from the path.
   */
  public static inline function getFullPathPack(path:String):String
  {
    return toFullPack(getPathPack(path));
  }
}
