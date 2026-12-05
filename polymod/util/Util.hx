package polymod.util;

import haxe.io.Bytes;
import haxe.io.Path;
import polymod.Polymod;
import polymod.format.BaseParseFormat;
import polymod.format.ParseRules;
import polymod.fs.PolymodFileSystem.IFileSystem;
import polymod.hscript._internal.Expr;
import polymod.hscript._internal.Interp;
import polymod.hscript._internal.PolymodScriptClass;
import polymod.hscript._internal.PolymodStaticClassReference;
#if unifill
import unifill.Unifill;
#end

using StringTools;

class Util
{
  /**
   * For a given file, return a list of all its parent directories.
   * @param filePath
   * @return Array<String>
   */
  public static function listAllParentDirs(filePath:String):Array<String>
  {
    var parentDirs:Array<String> = new Array<String>();
    var parentDir:String = filePath;
    while (parentDir != null && parentDir != "")
    {
      parentDirs.push(parentDir);
      parentDir = Path.directory(parentDir);

      // Prevent infinite loop
      if (parentDirs.contains(parentDir)) parentDir = null;
    }
    return parentDirs;
  }

  public static inline function isMergeOrAppend(id:String):Bool
  {
    return uIndexOf(id, PolymodConfig.mergeFolder) == 0 || uIndexOf(id, PolymodConfig.appendFolder) == 0;
  }

  public static function mergeAndAppendText(baseText:String, id:String, modIds:Array<String>, getModText:String->String->String, fileSystem:IFileSystem,
      parseRules:ParseRules = null):String
  {
    var text = baseText;

    for (modId in modIds)
    {
      var modDir = fileSystem.scanModDirectoriesForId(modId);

      if (fileSystem.exists(pathMerge(id, modDir)))
      {
        text = mergeText(text, id, modId, getModText, parseRules);
      }
      if (fileSystem.exists(pathAppend(id, modDir)))
      {
        text = appendText(text, id, modId, getModText, parseRules);
      }
    }

    return text;
  }

  /**
   * Filters a Unicode string to only contain characters that are valid in a filename.
   */
  public static function filterASCII(str:String):String
  {
    var filtered:String = "";
    for (i in 0...str.length)
    {
      var c = str.charCodeAt(i);
      if (c >= 32 && c <= 126)
      {
        filtered += str.charAt(i);
      }
    }
    return filtered;
  }

  /**
   * Looks for a '_merge' entry for an asset and tries to merge its contents into the original
   * With the following rules:
   * - Only applies to XML, TSV, and CSV files (identified by extension)
   * - Adds single nodes from the merged asset into the original
   * - If the original has that node too, it overwrites the original information
   * @param	baseText	the basic text file you're merging extra content into
   * @param	id	the name of the asset file
   * @param	getModText	a function for getting the mod's contribution
   * @param	mergeRules	formatting rules to help with merging
   * @return
   */
  public static function mergeText(baseText:String, id:String, modId:String = '', getModText:String->String->String, parseRules:ParseRules = null):String
  {
    var extension = uExtension(id, true);
    id = stripPrefix(id);
    var mergeFile = PolymodConfig.mergeFolder + sl() + id;
    // try the path first
    var format:BaseParseFormat = parseRules.get(id) ?? parseRules.get(extension) ?? parseRules.get('.$extension');
    if (format != null)
    {
      var mergeText = getModText(mergeFile, modId);
      return format.merge(baseText, mergeText, id);
    }
    else
    {
      Polymod.error(ASSET_MERGE_FAILED, "Could not merge file (" + id + "), no parse format was specified for extension (" + extension + ").");
      return baseText;
    }
    return baseText;
  }

  public static function appendText(baseText:String, id:String, modId:String, getModText:String->String->String, parseRules:ParseRules = null):String
  {
    var extension = uExtension(id, true);
    id = stripPrefix(id);
    // try the path first
    var format:BaseParseFormat = parseRules.get(id) ?? parseRules.get(extension) ?? parseRules.get('.$extension');
    if (format != null)
    {
      var appendText = getModText(Util.pathJoin(PolymodConfig.appendFolder, id), modId);
      return format.append(baseText, appendText, id);
    }
    return baseText;
  }

  public static function appendCSVOrTSV(baseText:String, appendText:String, id:String)
  {
    var lastChar = uCharAt(baseText, uLength(baseText) - 1);
    var joiner = '';
    var endLine = "\n";
    var crIndex = uIndexOf(baseText, "\r");
    var lfIndex = uIndexOf(baseText, "\n");

    if (crIndex != -1 && lfIndex == crIndex + 1)
    {
      endLine = "\r\n";
    }

    if (lastChar != "\n")
    {
      joiner = endLine;
    }

    var otherEndline = endLine == '\n' ? '\r\n' : '\n';
    appendText = uSplitReplace(appendText, otherEndline, endLine);

    return uCombine([baseText, joiner, appendText]);
  }

  public static function appendSpecialXML(a:String, b:String, headers:Array<String>, footers:Array<String>):String
  {
    a = stripXML(a, true, true, headers, footers);
    b = stripXML(b, true, true, headers, footers);

    var txt = '<?xml version="1.0" encoding="utf-8" ?>';
    txt = uCat(txt, "<data>");
    txt = uCat(txt, a);
    txt = uCat(txt, b);
    txt = uCat(txt, "</data>");

    return txt;
  }

  public static function appendXML(a:String, b:String):String
  {
    a = stripXML(a, false, true);
    b = stripXML(b, true, false);

    var txt = uCat(a, b);

    return txt;
  }

  public static function stripComments(txt:String):String
  {
    var start = uIndexOf(txt, "<!--");
    var end = uIndexOf(txt, "-->");
    while (start != -1 && end != -1)
    {
      var len = uLength(txt);
      var before = uSubstr(txt, 0, start);
      var after = uSubstr(txt, end + 3, len - (end + 3));
      txt = uCat(before, after);
      start = uIndexOf(txt, "<!--");
      end = uIndexOf(txt, "-->");
    }
    return txt;
  }

  public static function stripPathPrefix(value:String, prefix:String):String
  {
    var result = value;
    if (result.indexOf(prefix) == 0) result = result.substr(prefix.length);

    if (result.indexOf('/') == 0) result = result.substr(1);

    return result;
  }

  public static function trimLeadingWhiteSpace(txt:String):String
  {
    var white = ["\r", "\n", ' ', "\t"];
    var len = uLength(txt);
    for (w in white)
    {
      while (uIndexOf(txt, w) == 0)
      {
        txt = uSubstr(txt, 1, len - 1);
        len--;
      }
    }
    return txt;
  }

  public static function trimTrailingWhiteSpace(txt:String):String
  {
    var white = ["\r", "\n", ' ', "\t"];
    var len = uLength(txt);
    for (w in white)
    {
      while (uCharAt(txt, len - 1) == w)
      {
        txt = uSubstr(txt, 0, len - 1);
        len--;
      }
    }
    return txt;
  }

  public static function stripXML(txt:String, stripHeader:Bool = true, stripFooter:Bool = true, headers:Array<String> = null,
      footers:Array<String> = null):String
  {
    txt = stripComments(txt);

    if (stripHeader)
    {
      if (uIndexOf(txt, "<?xml") == 0)
      {
        var i = uIndexOf(txt, '>');
        txt = uSubstr(txt, i + 1, uLength(txt) - (i + 1));
        txt = trimLeadingWhiteSpace(txt);
      }
      if (uIndexOf(txt, "<data") == 0)
      {
        var i = uIndexOf(txt, '>');
        txt = uSubstr(txt, i + 1, uLength(txt) - (i + 1));
        txt = trimLeadingWhiteSpace(txt);
      }
      if (headers != null)
      {
        for (header in headers)
        {
          if (uIndexOf(txt, header) == 0)
          {
            var i = uIndexOf(txt, '>');
            txt = uSubstr(txt, (i + 1), uLength(txt) - (i + 1));
            txt = trimLeadingWhiteSpace(txt);
          }
        }
      }
    }
    if (stripFooter)
    {
      txt = trimTrailingWhiteSpace(txt);
      var ulen = uLength(txt);
      if (uLastIndexOf(txt, "</data>") == ulen - 7)
      {
        txt = uSubstr(txt, 0, ulen - 7);
      }
      if (footers != null)
      {
        for (footer in footers)
        {
          txt = trimTrailingWhiteSpace(txt);
          var ulen = uLength(txt);
          var footerlen = uLength(footer);
          if (uLastIndexOf(txt, footer) == ulen - footerlen)
          {
            txt = uSubstr(txt, 0, ulen - footerlen);
          }
        }
      }
    }
    return txt;
  }

  public static inline function pathMerge(id:String, modDir:String = ''):String
  {
    return appendPrefix(pathSpecial(id, PolymodConfig.mergeFolder, modDir), withTrailingSlash(Path.normalize(Polymod.modRoot)));
  }

  private static inline function pathAppend(id:String, modDir:String = ''):String
  {
    return appendPrefix(pathSpecial(id, PolymodConfig.appendFolder, modDir), withTrailingSlash(Path.normalize(Polymod.modRoot)));
  }

  public static inline function stripPrefix(id:String, prefix:String = 'assets/'):String
  {
    if (id.startsWith(prefix))
    {
      return uSubstr(id, prefix.length);
    }
    return id;
  }

  public static inline function appendPrefix(id:String, prefix:String = 'assets/'):String
  {
    if (id.startsWith(prefix))
    {
      return id;
    }
    return prefix + id;
  }

  public static function pathSpecial(id:String, special:String = '', theDir:String = ''):String
  {
    #if (sys || nodefs || html5)
    id = stripPrefix(id);
    var thePath = uCombine([theDir, sl(), special, sl(), id]);
    return thePath;
    #else
    return '';
    #end
  }

  public static function pathJoin(a:String, b:String):String
  {
    var aSlash = (uLastIndexOf(a, '/') == uLength(a) - 1 || uLastIndexOf(a, '\\') == uLength(a) - 1);
    var bSlash = (uIndexOf(b, '/') == 0 || uIndexOf(b, '\\') == 0);
    var str = '';
    if (aSlash || bSlash)
    {
      str = Util.uCombine([a, b]);
    }
    else
    {
      str = Util.uCombine([a, sl(), b]);
    }
    str = cleanSlashes(str);
    return str;
  }

  public static function cleanSlashes(str:String):String
  {
    str = uSplitReplace(str, '\\', '/');
    str = uSplitReplace(str, '//', '/');
    return str;
  }

  public static function withTrailingSlash(str:String):String
  {
    var result = cleanSlashes(str);

    if (uLastIndexOf(result, '/') != uLength(result) - 1)
    {
      result += '/';
    }

    return result;
  }

  public static inline function sl():String
  {
    return '/';
  }

  @:access(haxe.xml.Xml)
  public static inline function copyXml(data:Xml, parent:Xml = null):Xml
  {
    var c:Xml = null;
    if (data.nodeType == Xml.Element)
    {
      c = Xml.createElement(data.nodeName);
      for (att in data.attributes())
      {
        c.set(att, data.get(att));
      }
      for (el in data.elements())
      {
        c.addChild(copyXml(el, c));
      }
    }
    else if (data.nodeType == Xml.PCData)
    {
      c = Xml.createPCData(data.nodeValue);
    }
    else if (data.nodeType == Xml.CData)
    {
      c = Xml.createCData(data.nodeValue);
    }
    else if (data.nodeType == Xml.Comment)
    {
      c = Xml.createComment(data.nodeValue);
    }
    else if (data.nodeType == Xml.DocType)
    {
      c = Xml.createDocType(data.nodeValue);
    }
    else if (data.nodeType == Xml.ProcessingInstruction)
    {
      c = Xml.createProcessingInstruction(data.nodeValue);
    }
    else if (data.nodeType == Xml.Document)
    {
      c = Xml.createDocument();
      for (el in data.elements())
      {
        c.addChild(copyXml(el, c));
      }
    }
    @:privateAccess c.parent = parent;
    return c;
  }

  public static function getZipFileTree(zipEntries:List<haxe.zip.Entry>):Map<String, Dynamic>
  {
    var tree:Map<String, Dynamic> = new Map<String, Dynamic>();

    for (entry in zipEntries) {
      var path = entry.fileName;

      if (path == "" || path.endsWith("/")) continue;
      var parts = path.split("/").filter(p -> p != "");
      if (parts.length == 0) continue;

      var current = tree;
      for (dirName in parts) {
        if (!current.exists(dirName)) {
          current.set(dirName, new Map<String, Dynamic>());
        }

        current = cast current.get(dirName);
      }

      var fileName = parts[parts.length - 1];
      current.set(fileName, fileName);
    }

    return tree;
  }

  /**
   * Runs the 'Inflate' decompression algorithm on the raw compressed bytes
   * and returns the uncompressed data.
   *
   * @param bytes A raw block of compressed bytes
   * @return A raw block of uncompressed bytes
   */
  public static function unzipBytes(compressedBytes:Bytes)
  {
    var returnBuf = new haxe.io.BytesBuffer();

    // Initialize the Inflate algorithm.
    var bytesInput = new haxe.io.BytesInput(compressedBytes);
    var inflater = new haxe.zip.InflateImpl(bytesInput, false, false);

    // Read and inflate the bytes in chunks of 65,535 bytes.
    var unzipBuf = Bytes.alloc(65535);
    var bytesRead = inflater.readBytes(unzipBuf, 0, unzipBuf.length);
    while (bytesRead == unzipBuf.length)
    {
      returnBuf.addBytes(unzipBuf, 0, bytesRead);
      bytesRead = inflater.readBytes(unzipBuf, 0, unzipBuf.length);
    }
    // Add the last chunk of bytes to the return buffer.
    returnBuf.addBytes(unzipBuf, 0, bytesRead);

    // Return the uncompressed bytes.
    return returnBuf.getBytes();
  }

  /**
   * String concatenation	with UTF-8 compatibility.
   * @param a
   * @param b
   * @return String
   */
  public static function uCat(a:String, b:String):String
  {
    var sb = new StringBuf();
    sb.add(Std.string(a));
    sb.add(Std.string(b));
    return sb.toString();
  }

  public static function uCharAt(str:String, index:Int):String
  {
    #if unifill
    return Unifill.uCharAt(str, index);
    #else
    return str.charAt(index);
    #end
  }

  public static function uJoin(arr:Array<String>, token:String):String
  {
    var sb = new StringBuf();
    var i = 0;
    for (str in arr)
    {
      sb.add(str);
      if (i != arr.length - 1)
      {
        sb.add(token);
      }
      i++;
    }
    return sb.toString();
  }

  public static function uCombine(arr:Array<String>):String
  {
    var sb = new StringBuf();
    for (str in arr)
    {
      sb.add(str);
    }
    return sb.toString();
  }

  public static function uExtension(str:String, lowerCase:Bool = false):String
  {
    var extension = Path.extension(str);
    if (lowerCase)
    {
      extension = extension.toLowerCase();
    }
    return extension;
  }

  public static inline function uIndexOf(str:String, substr:String, ?startIndex:Int):Int
  {
    #if unifill
    return Unifill.uIndexOf(str, substr, startIndex);
    #else
    return str.indexOf(substr, startIndex);
    #end
  }

  public static inline function uLastIndexOf(str:String, value:String, ?startIndex:Int):Int
  {
    #if unifill
    return Unifill.uLastIndexOf(str, value, startIndex);
    #else
    return str.lastIndexOf(value, startIndex);
    #end
  }

  public static inline function uLength(str:String):Int
  {
    #if unifill
    return Unifill.uLength(str);
    #else
    return str.length;
    #end
  }

  public static function uPathPop(str:String):String
  {
    #if unifill
    var path = Unifill.uSplit(str, '/');
    path.pop();
    return path.join('/');
    #else
    var path = str.split('/');
    path.pop();
    return path.join('/');
    #end
  }

  public static function uTrimFinalCharIf(str:String, match:String):String
  {
    var uLength = Util.uLength(str);
    var last = Util.uLastIndexOf(str, match);
    if (last == uLength - 1)
    {
      str = Util.uSubstr(str, 0, uLength - 1);
      uLength = Util.uLength(str);
    }
    return str;
  }

  public static function uTrimFinalEndlines(str:String):String
  {
    var done = false;
    while (!done)
    {
      var fix = Util.uTrimFinalCharIf(str, "\n");
      fix = Util.uTrimFinalCharIf(fix, "\r");
      if (fix == str)
      {
        done = true;
      }
      else
      {
        str = fix;
      }
    }
    return str;
  }

  public static function uTrimFirstCharIf(str:String, match:String):String
  {
    var uLength = Util.uLength(str);
    var first = Util.uIndexOf(str, match);
    if (first == 0)
    {
      str = Util.uSubstr(str, 1, uLength);
      uLength = Util.uLength(str);
    }
    return str;
  }

  public static function uTrimFirstEndlines(str:String):String
  {
    var done = false;
    while (!done)
    {
      var fix = Util.uTrimFirstCharIf(str, "\n");
      fix = Util.uTrimFirstCharIf(fix, "\r");
      if (fix == str)
      {
        done = true;
      }
      else
      {
        str = fix;
      }
    }
    return str;
  }

  public static inline function uSplit(str:String, substr:String):Array<String>
  {
    #if unifill
    return Unifill.uSplit(str, substr);
    #else
    return str.split(substr);
    #end
  }

  public static function uSplitReplace(s:String, substr:String, by:String):String
  {
    if (uIndexOf(s, substr) == -1) return s;

    var arr = uSplit(s, substr);

    if (arr == null || arr.length < 2) return s;

    var sb:StringBuf = new StringBuf();
    for (i in 0...arr.length)
    {
      var bit = arr[i];
      sb.add(bit);
      if (i != arr.length - 1)
      {
        sb.add(by);
      }
    }

    return sb.toString();
  }

  public static inline function uSubstr(str:String, pos:Int, ?len:Int):String
  {
    #if unifill
    return Unifill.uSubstr(str, pos, len);
    #else
    return str.substr(pos, len);
    #end
  }

  public static inline function uSubstring(str:String, startIndex:Int, ?endIndex:Int):String
  {
    #if unifill
    return Unifill.uSubstring(str, startIndex, endIndex);
    #else
    return str.substring(startIndex, endIndex);
    #end
  }

  @:generic
  public static function filterUnique<T>(input:Array<T>)
  {
    var output = [];
    for (item in input)
    {
      if (output.indexOf(item) == -1)
      {
        // Item not yet in output array
        output.push(item);
      }
    }
    return output;
  }

  /**
   * Traverses an `Array<String>` while ignoring case, returning the first occurrence of `x`.
   * This function respects the value of `PolymodConfig.caseInsensitiveZipLoading`, unless `ignoreConfig` is true,
   * where it will always act like `indexOf` instead.
   * @param arr The string array to traverse.
   * @param x The string to search for, disregarding case.
   * @param fromIndex If specified, the search will begin from that index. See the base array equivalent for more details.
   * @return An `Int`, representing the first occurrence of `x` in the array. Will be -1 if not found.
   */
  public static function indexOfInsens(arr:Array<String>, x:String, ?fromIndex:Int):Int
  {
    if (arr.length == 0) return -1;
    if (!PolymodConfig.caseInsensitiveZipLoading) return arr.indexOf(x, fromIndex);

    var i:Int = fromIndex ?? 0;
    if (i < 0)
    {
      i += arr.length;
      if (i < 0) i = 0;
    }
    x = x.toLowerCase();
    while (i < arr.length)
    {
      if (arr[i].toLowerCase() == x) return i;
      i++;
    }
    return -1;
  }

  /**
   * A shortcut for `indexOfInsens(...) != -1`, acting as an case-insensitive string existence check.
   * @param arr The string array to traverse.
   * @param x The string to search, disregarding case.
   * @param ignoreConfig Whether to ignore the value of `Polymod.caseInsensitiveZipLoading`.
   * @return A `Bool`, representing whether `x` is present in the array.
   */
  public static inline function containsInsens(arr:Array<String>, x:String):Bool
  {
    return indexOfInsens(arr, x) != -1;
  }

  public static function fetchCallStack(exception:Bool = true):String {
    var errorMessage:String = "";
    var callStack:Array<haxe.CallStack.StackItem> = haxe.CallStack.exceptionStack(true);

    for (stackItem in callStack)
    {
      switch (stackItem)
      {
        case FilePos(innerStackItem, file, line, column):
          errorMessage += ' in ${file}#${line}';
          if (column != null) errorMessage += ':${column}';
        case CFunction:
          errorMessage += '[Function] ';
        case Module(m):
          errorMessage += '[Module(${m})] ';
        case Method(classname, method):
          errorMessage += '[Function(${classname}.${method})] ';
        case LocalFunction(v):
          errorMessage += '[LocalFunction(${v})] ';
      }
      errorMessage += '\n';
    }

    return errorMessage;
  }

  public static function getSuperClasses(obj:Dynamic):Array<String>
  {
    var cls = Type.getClass(obj) ?? Type.resolveClass(getTypeNameOf(obj));
    if (cls == null) return [];

    var superCls:Dynamic = Type.getSuperClass(cls);
    if (superCls == null) return [];

    var superClassList:Array<String> = [];
    while (superCls != null)
    {
      superClassList.push(Type.getClassName(superCls));
      superCls = Type.getSuperClass(superCls);
    }
    return superClassList;
  }

  public static function getTypeNameOf(obj:Dynamic):String
  {
    #if cpp
    var direct:Null<Class<Dynamic>> = Type.getClass(obj);
    if (direct != null) return Type.getClassName(direct);
    #end

    var type = Type.typeof(obj);
    #if hl var result:String = #else return #end switch (type)
    {
      case TClass(cls):
        #if js
        // On JavaScript, Std.string(cls) produces a string representation of the ENTIRE class, rather than just the name.
        untyped cls.__name__;
        #else
        Std.string(cls);
        #end
      case TEnum(enm):
        Std.string(enm);
      case TObject: // Anonymous object or class type
        // We assume that if we cannot get the class name then it must be an object
        #if hl
        // A bit hacky but it's what the HL implementation does too, except this one avoids a null access error.
        obj.__name__ ?? 'Object';
        #else
        Type.getClassName(obj) ?? 'Object';
        #end
      default:
        Std.string(type);
    }
    #if hl
    return result.replace('$', '');
    #end
  }

  public static function getScriptClassName(cls:Dynamic):Null<String>
  {
    var clsName:Null<String> = null;
    if (Std.isOfType(cls, PolymodStaticClassReference))
    {
      clsName = cast(cls, PolymodStaticClassReference).getFullyQualifiedName();
    }
    else if (Std.isOfType(cls, PolymodScriptClass))
    {
      clsName = cast(cls, PolymodScriptClass).fullyQualifiedName;
    }
    else if (Std.isOfType(cls, String))
    {
      clsName = cast cls;
      if (Interp.findScriptInterfaceDescriptor(clsName) != null)
      {
        return clsName;
      }
      else if (Interp.findScriptClassDescriptor(clsName) != null)
      {
        return clsName;
      }
    }
    return clsName;
  }

  /**
   * Retrieves the fully qualified name of a scripted type declaration.  
   * Scripted type declarations include `ClassDecl`s, `EnumDecl`s,
   * and anything that is an extension of `ModuleType`.
   * @param moduleType The module type.
   * @return String
   */
  public static inline function getFullyQualifiedName(moduleType:ModuleType):String
  {
    if (moduleType.pkg != null && moduleType.pkg.length > 0)
    {
      return moduleType.pkg.join('.') + '.' + moduleType.name;
    }
    return moduleType.name;
  }

  /**
   * Retrieves the full qualified name of a scripted class declaration.
   * @param clsDecl The class declaration.
   * @return String
   */
  @:deprecated('Use getFullyQualifiedName instead.')
  public static inline function getFullClassName(clsDecl:ClassDecl):String
  {
    if (clsDecl.pkg != null && clsDecl.pkg.length > 0)
    {
      return clsDecl.pkg.join('.') + '.' + clsDecl.name;
    }
    return clsDecl.name;
  }

  /**
   * Retrieves the full qualified name for a scripted enum declaration.
   * @param enumDecl The enum declaration.
   * @return String
   */
  @:deprecated('Use getFullyQualifiedName instead.')
  public static inline function getFullEnumClass(enumDecl:EnumDecl):String
  {
    return (enumDecl.pkg != null && enumDecl.pkg.length > 0) ? '${enumDecl.pkg.join('.')}.${enumDecl.name}' : enumDecl.name;
  }
}
