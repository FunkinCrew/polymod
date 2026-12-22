package polymod.backends;

import polymod.Polymod.FrameworkParams;
import polymod.Polymod;
import polymod.PolymodAssets.PolymodAssetType;
import polymod.backends.PolymodAssetLibrary;
import polymod.fs.PolymodFileSystem.IFileSystem;
import polymod.fs.PolymodFileSystem;
import polymod.util.ThreadSafety.SafeMap;
import polymod.util.Util;
import thx.Set;

using StringTools;

#if lime
import lime.system.ThreadPool;
#end
#if openfl
import openfl.text.Font as OpenFLFont;
#end
#if unifill
import unifill.Unifill;
#end
#if (lime && !nme && !macro)
import lime.app.Future;
import lime.graphics.Image;
import lime.net.HTTPRequest;
import lime.text.Font;
import lime.utils.Assets;
import lime.utils.Bytes;
#if (lime >= '4.0.0')
import lime.media.AudioBuffer;
import lime.utils.AssetLibrary as LimeAssetLibrary;
import lime.utils.AssetType;
#else
import lime.Assets.AssetLibrary as LimeAssetLibrary;
import lime.Assets.AssetType;
import lime.audio.AudioBuffer;
#end
#end

#if (!lime || nme)
class LimeBackend extends StubBackend
{
  public function new()
  {
    super();
    Polymod.error(BACKEND_INIT_FAILED, 'LimeBackend requires the lime library, did you forget to install it?', INIT);
  }

  public function preloadImagesToCache():Void
  {
    Polymod.error(BACKEND_INIT_FAILED, 'LimeBackend requires the lime library, did you forget to install it?', INIT);
  }

  public function preloadSoundsToCache():Void
  {
    Polymod.error(BACKEND_INIT_FAILED, 'LimeBackend requires the lime library, did you forget to install it?', INIT);
  }
}
#else
#if (!nme && !macro && lime)
class LimeBackend implements IBackend
{
  // STATIC:

  static var defaultAssetLibraries:SafeMap<LimeAssetLibrary> = null;

  /**
   * Find all the registered access libraries and store keyed references to them
   */
  private static function getDefaultAssetLibraries()
  {
    if (defaultAssetLibraries == null)
    {
      defaultAssetLibraries = new SafeMap<LimeAssetLibrary>();

      // I don't like having to do this but there's no other way, hope the internals don't change!
      var libraries = @:privateAccess lime.utils.Assets.libraries;

      // Find every asset library and make a copy of it
      for (key in libraries.keys())
      {
        defaultAssetLibraries.set(key, lime.utils.Assets.getLibrary(key));
      }
    }
    return defaultAssetLibraries;
  }

  /**
   * Re-register all the asset libraries recorded by `getDefaultAssetLibraries()`
   */
  private static function restoreDefaultAssetLibraries()
  {
    if (defaultAssetLibraries != null)
    {
      for (key in defaultAssetLibraries.keys())
      {
        Assets.registerLibrary(key, defaultAssetLibraries.get(key));
      }
    }
  }

  // Instance:
  public var polymodLibrary:PolymodAssetLibrary;
  public var modLibraries(default, null):Map<String, LimeModLibrary>;

  public function new() {}

  /**
   * Initialize the Lime backend.
   *
   * @param params Parameters
   * @return Bool
   */
  public function init(?params:FrameworkParams):Bool
  {
    // Get all the default asset libraries:
    var defaultLibraries = getDefaultAssetLibraries();

    modLibraries = new Map<String, LimeModLibrary>();

    var hasMoreThanDefault = false;
    for (key in defaultLibraries.keys())
    {
      if (key != 'default')
      {
        hasMoreThanDefault = true;
        break;
      }
    }

    if (params == null)
    {
      // Prevent null object reference errors.
      params = {};
    }

    if (hasMoreThanDefault && params.assetLibraryPaths == null)
    {
      Polymod.error(BACKEND_LIME_MISSING_ASSET_LIBRARY_INFO,
        'Your Lime/OpenFL configuration is using custom asset libraries, but you have not provided the frameworkParams.assetLibraryPaths parameter in Polymod.init() that tells Polymod which asset libraries to expect and what their mod sub-directory prefixes should be.',
        INIT);
      return false;
    }

    // Wrap each asset library in `LimeModLibrary`, register it with Lime, and store it here
    for (key in defaultLibraries.keys())
    {
      var pathPrefix = '';
      if (hasMoreThanDefault)
      {
        if (!params.assetLibraryPaths.exists(key) && key != 'default')
        {
          Polymod.error(BACKEND_LIME_MISSING_ASSET_LIBRARY_REFERENCE,
            "Your Lime/OpenFL configuration is using custom asset libraries, and you provided frameworkParams in Polymod.init(), but we couldn't find a match for this asset library: (" +
            key + ')',
            INIT);
          return false;
        }
        else
        {
          pathPrefix = params.assetLibraryPaths.get(key) ?? '';
        }
      }
      var fallbackLibrary = defaultLibraries.get(key);
      // Prevent recursion when reinitializing Polymod.
      while (Std.isOfType(fallbackLibrary, LimeModLibrary))
      {
        fallbackLibrary = cast(fallbackLibrary, LimeModLibrary).getFallbackLibrary();
      }

      if (params.coreAssetRedirect != null)
      {
        fallbackLibrary = new LimeCoreLibrary(this, fallbackLibrary, params.coreAssetRedirect, pathPrefix, key);
      }

      var modLibrary = buildModLibrary(fallbackLibrary, pathPrefix, key);
      modLibraries.set(key, modLibrary);
    }

    for (key in modLibraries.keys())
    {
      registerLibrary(key, modLibraries.get(key));
    }

    return true;
  }

  function buildModLibrary(fallbackLibrary:LimeAssetLibrary, pathPrefix:String, libraryId:String):LimeModLibrary
  {
    return new LimeModLibrary(this, fallbackLibrary, pathPrefix, libraryId);
  }

  function registerLibrary(name:String, library:LimeAssetLibrary):Void
  {
    if (name == null || name == '')
    {
      name = 'default';
    }
    @:privateAccess
    if (lime.utils.Assets.libraries.exists(name))
    {
      @:privateAccess
      if (lime.utils.Assets.libraries.get(name) == library)
      {
        return;
      }
      else
      {
        unloadLibrary(name);
      }
    }

    if (library != null)
    {
      @:privateAccess
      library.onChange.add(lime.utils.Assets.library_onChange);
    }

    @:privateAccess
    lime.utils.Assets.libraries.set(name, library);
  }

  function unloadLibrary(name:String):Void
  {
    #if (tools && !display)
    if (name == null || name == '')
    {
      name = 'default';
    }

    @:privateAccess
    var library = lime.utils.Assets.libraries.get(name);

    if (library != null)
    {
      // lime.utils.Assets.cache.clear(name + ":");
      @:privateAccess
      library.onChange.remove(lime.utils.Assets.library_onChange);
      // library.unload();
    }

    @:privateAccess
    lime.utils.Assets.libraries.remove(name);
    #end
  }

  /**
   * Gets called when the backend is being destroyed.
   * This happens when `Polymod.init()` is called again, which means mods are being reloaded.
   */
  public function destroy()
  {
    polymodLibrary = null;
    restoreDefaultAssetLibraries();
    for (key in modLibraries.keys())
    {
      var modLibrary = modLibraries.get(key);
      modLibrary.destroy();
      modLibraries.remove(key);
    }
    modLibraries = null;
  }

  public function exists(id:String):Bool
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    return symbol.exists();
  }

  public function getBytes(id:String):Null<Bytes>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var bytes = symbol.library.getBytes(symbol.modId);
    return bytes;
  }

  public function getText(id:String):Null<String>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var text = symbol.library.getText(symbol.modId);
    return text;
  }

  public function loadBytes(id:String):lime.app.Future<Bytes>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var bytesFuture = symbol.library.loadBytes(symbol.modId);
    return bytesFuture;
  }

  public function loadText(id:String):lime.app.Future<String>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var textFuture = symbol.library.loadText(symbol.modId);
    return textFuture;
  }

  #if openfl
  public function getBitmapData(id:String):Null<openfl.display.BitmapData>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var bytes = symbol.library.getBitmapData(symbol.modId);
    return bytes;
  }

  public function getSound(id:String):Null<openfl.media.Sound>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var text = symbol.library.getSound(symbol.modId);
    return text;
  }

  public function loadBitmapData(id:String):lime.app.Future<openfl.display.BitmapData>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var bytesFuture = symbol.library.loadBitmapData(symbol.modId);
    return bytesFuture;
  }

  public function loadSound(id:String):lime.app.Future<openfl.media.Sound>
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var textFuture = symbol.library.loadSound(symbol.modId);
    return textFuture;
  }
  #end

  public function getPath(id:String):String
  {
    var symbol = new IdAndLibrary(id, modLibraries);
    var path = symbol.library.getPath(symbol.modId);
    return path;
  }

  public function list(?type:PolymodAssetType):Array<String>
  {
    if (modLibraries == null) return [];

    var arr = [];
    for (modLibrary in modLibraries)
    {
      // Get the list of all assets.
      var items = modLibrary.list(null);

      // Filter out assets that don't match the type.
      items = items.filter((item:String) -> {
        // Use existsPoly() instead of exists() because exists() converts to a LimeAssetType.
        return modLibrary.existsPoly(item, type);
      });

      // Add the assets to the list.
      arr = arr.concat(items);
    }

    // Filter out duplicates.
    arr = Util.filterUnique(arr);

    return arr;
  }

  public function listLibraries():Array<String>
  {
    if (modLibraries == null) return [];

    return [for (i in modLibraries.keys()) i];
  }

  public function clearCache():Void
  {
    if (defaultAssetLibraries != null)
    {
      for (key in Assets.cache.audio.keys())
      {
        Assets.cache.audio.remove(key);
      }
      for (key in Assets.cache.font.keys())
      {
        Assets.cache.font.remove(key);
      }
      for (key in Assets.cache.image.keys())
      {
        Assets.cache.image.remove(key);
      }
    }
  }

  public function preloadImagesToCache():Void
  {
    // On HTML5, we need to call `loadImage()` on all images before they can be later loaded synchronously.
    for (modLibrary in modLibraries)
    {
      modLibrary.preloadImagesToCache();
    }
  }

  public function preloadSoundsToCache():Void
  {
    // On HTML5, we need to call `loadAudioBuffer()` on all sounds before they can be later loaded synchronously.
    for (modLibrary in modLibraries)
    {
      modLibrary.preloadSoundsToCache();
    }
  }
}

@:nullSafety
class LimeModLibrary extends LimeAssetLibrary
{
  /**
   * Convert from Lime's AssetType to PolymodAssetType.
   *
   * @param assetType The asset type to convert.
   * @return The converted asset type.
   */
  public static function limeToPoly(assetType:AssetType):PolymodAssetType
  {
    return switch (assetType)
    {
      case AssetType.BINARY: PolymodAssetType.BYTES;
      case AssetType.FONT: PolymodAssetType.FONT;
      case AssetType.IMAGE: PolymodAssetType.IMAGE;
      case AssetType.MUSIC: PolymodAssetType.AUDIO_MUSIC;
      case AssetType.SOUND: PolymodAssetType.AUDIO_SOUND;
      case AssetType.MANIFEST: PolymodAssetType.MANIFEST;
      case AssetType.TEMPLATE: PolymodAssetType.TEMPLATE;
      case AssetType.TEXT: PolymodAssetType.TEXT;
      default: PolymodAssetType.UNKNOWN;
    }
  }

  /**
   * Convert from PolymodAssetType to Lime AssetType.
   *
   * @param assetType The asset type to convert.
   * @return The converted asset type.
   */
  public static function polyToLime(assetType:PolymodAssetType):AssetType
  {
    return switch (assetType)
    {
      case PolymodAssetType.BYTES: AssetType.BINARY;
      case PolymodAssetType.TEXT: AssetType.TEXT;
      case PolymodAssetType.IMAGE: AssetType.IMAGE;
      case PolymodAssetType.FONT: AssetType.FONT;
      case PolymodAssetType.AUDIO_GENERIC: AssetType.SOUND;
      case PolymodAssetType.AUDIO_MUSIC: AssetType.MUSIC;
      case PolymodAssetType.AUDIO_SOUND: AssetType.SOUND;
      case PolymodAssetType.MANIFEST: AssetType.MANIFEST;
      case PolymodAssetType.TEMPLATE: AssetType.TEMPLATE;
      case PolymodAssetType.VIDEO: AssetType.BINARY;
      case PolymodAssetType.UNKNOWN: AssetType.BINARY;
      default: AssetType.BINARY;
    }
  }

  public var pathPrefix:String;
  public var libraryId:String;

  var b:LimeBackend;
  var p:PolymodAssetLibrary;
  var fallback:LimeAssetLibrary;
  var type(default, null):Map<String, AssetType> = [];

  #if html5
  /**
   * Preload images on HTML5 to allow images to be loaded synchronously.
   * This doesn't break mods.
   */
  var imageCache:Map<String, lime.graphics.Image>;

  /**
   * Preload sounds on HTML5 to allow sounds to be load synchronously.
   */
  var soundCache:Map<String, AudioBuffer>;
  #end

  public function new(backend:LimeBackend, fallback:LimeAssetLibrary, pathPrefix:String = '', libraryId:String = 'default')
  {
    b = backend;
    p = b.polymodLibrary;
    this.pathPrefix = pathPrefix;
    this.libraryId = libraryId;
    this.fallback = fallback;
    super();

    #if html5
    imageCache = new Map<String, lime.graphics.Image>();
    soundCache = new Map<String, AudioBuffer>();

    #if !POLYMOD_DISABLE_WEB_PRELOAD
    // This step is opt-out because not all games can benefit from this
    // Funkin' for example bumps the web memory to 10GB with Memory Rework and Great Sorting
    @:nullSafety(Off)
    preloadImagesToCache();
    @:nullSafety(Off)
    preloadSoundsToCache();
    #end

    #end
  }

  @:nullSafety(Off)
  public function destroy():Void
  {
    b = null;
    p = null;
    fallback = null;
    type = null;
  }

  public function getFallbackLibrary():Null<LimeAssetLibrary>
  {
    return fallback;
  }

  function fallbackExists(id:String, ?type:String) {
    // Null safety in Lime please?
    @:nullSafety(Off)
    return fallback != null && fallback.exists(id, type);
  }

  public function preloadImagesToCache():Void
  {
    // On HTML5, we need to call `loadImage()` on all images before they can be later loaded synchronously.

    for (imageAsset in this.list(AssetType.IMAGE))
    {
      var symbol = new IdAndLibrary(imageAsset, this);
      var filePath = p.file(symbol.modId);

      #if html5
      if (imageCache.exists(filePath)) continue;
      #end

      loadImage(imageAsset);
    }
  }

  public function preloadSoundsToCache():Void
  {
    // On HTML5, we need to call `loadImage()` on all sounds before they can be later loaded synchronously.

    for (soundAsset in this.list(AssetType.SOUND))
    {
      var symbol = new IdAndLibrary(soundAsset, this);
      var filePath = p.file(symbol.modId);

      #if html5
      if (soundCache.exists(filePath)) continue;
      #end

      loadAudioBuffer(soundAsset);
    }
  }

  public override function getAsset(id:String, assetType:String):Null<Dynamic>
  {
    if (assetType == TEXT) return getText(id);

    var symbol = new IdAndLibrary(id, this);

    // Check for a modded asset.
    if (p.check(symbol.modId, limeToPoly(cast assetType)))
    {
      // Load the modded asset.
      return super.getAsset(id, assetType);
    }
    else if ((fallback != null))
    {
      // Load the base asset.
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getAsset(localePath, assetType);
      }
      else
      {
        return fallback.getAsset(id, assetType);
      }
    }
    // No fallback.
    return null;
  }

  /**
   * Returns true if the asset of the given id and type exists.
   * Takes into account mods and locales, if available.
   */
  public override function exists(id:String, assetType:String):Bool
  {
    if (id == null) return false;

    var symbol = new IdAndLibrary(id, this);
    // We have to convert the LimeAssetType to a PolymodAssetType.
    if (p.check(symbol.modId, limeToPoly(cast assetType)))
    {
      // Found a modded asset.
      return true;
    }
    else if ((fallback != null))
    {
      // Check the base asset.
      return existsDefault(id, assetType);
    }
    // No fallback.
    return false;
  }

  // When are they going to add overloads ugh.
  public function existsPoly(id:String, assetType:PolymodAssetType):Bool
  {
    if (id == null) return false;

    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId, assetType))
    {
      // Found a modded asset.
      return true;
    }
    else if ((fallback != null))
    {
      // Check the base asset.
      return existsDefault(id, assetType);
    }
    // No fallback.
    return false;
  }

  /**
   * Returns true if the asset of the given id and type exists.
   * Takes into account locales, but not mods.
   */
  function existsDefault(id:String, assetType:String):Bool
  {
    #if firetongue
    if (p.localePrefix != null)
    {
      var localePath = Util.pathJoin(p.localePrefix, p.prependAssetsPrefix(id));
      if (fallbackExists(localePath, assetType))
      {
        return true;
      }
    }
    // Else, FireTongue not enabled.
    #end
    return fallbackExists(id, assetType);
  }

  public override function getAudioBuffer(id:String):Null<AudioBuffer>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      var filePath = p.file(symbol.modId);
      #if html5
      if (soundCache.exists(filePath))
      {
        return soundCache.get(filePath);
      }
      #end
      var buffer:AudioBuffer = AudioBuffer.fromFile(p.file(symbol.modId));

      if (buffer == null)
      {
        var bytes:Null<haxe.io.Bytes> = p.fileSystem.getFileBytes(p.file(symbol.modId));
        if (bytes != null)
        {
          buffer = AudioBuffer.fromBytes(bytes);
        }
      }
      #if html5
      soundCache.set(filePath, buffer);
      #end

      return buffer;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getAudioBuffer(localePath);
      }
      else
      {
        return fallback.getAudioBuffer(id);
      }
    }
    return null;
  }

  public override function getBytes(id:String):Null<Bytes>
  {
    var symbol = new IdAndLibrary(id, this);
    var file = p.file(symbol.modId);
    if (p.check(symbol.modId))
    {
      return p.fileSystem.getFileBytes(p.file(symbol.modId));
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getBytes(localePath);
      }
      else
      {
        return fallback.getBytes(id);
      }
    }
    return null;
  }

  public override function getFont(id:String):Null<Font>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      var font:Null<Font> = #if openfl OpenFLFont #else Font #end.fromFile(p.file(symbol.modId));

      if (font == null)
      {
        var bytes:Null<Bytes> = p.fileSystem.getFileBytes(p.file(symbol.modId));
        if (bytes != null)
        {
          font = #if openfl OpenFLFont #else Font #end.fromBytes(bytes);
        }
      }

      #if openfl
      @:privateAccess if (!OpenFLFont.__fontByName.exists(font.name)) OpenFLFont.registerFont(font);
      #end

      return font;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getFont(localePath);
      }
      else
      {
        return fallback.getFont(id);
      }
    }
    return null;
  }

  public override function getImage(id:String):Null<Image>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      #if html5
      // NOTE: HTML5 does not like Images.fromBytes because images can't be loaded synchronously.
      // So we cache the image data in a Bytes object and load it asynchronously.
      var filePath = p.file(symbol.modId);
      if (imageCache.exists(filePath))
      {
        return imageCache.get(filePath);
      }
      else
      {
        // LimeBackend has a function to precache mod images when a mod is added,
        // and any HTML5-based file systems need to call it.

        // If the image isn't cached, tough luck.
        return null;
      }
      #else
      // Other platforms don't have these issues with images,
      // and other file types can be loaded synchronously.
      var image:Image = Image.fromFile(p.file(symbol.modId));

      if (image == null)
      {
        var bytes:Null<haxe.io.Bytes> = p.fileSystem.getFileBytes(p.file(symbol.modId));
        if (bytes == null) return null;
        image = Image.fromBytes(bytes);
      }

      return image;
      #end
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getImage(localePath);
      }
      else
      {
        return fallback.getImage(id);
      }
    }
    return null;
  }

  #if openfl
  public function getBitmapData(id:String):Null<openfl.display.BitmapData>
  {
    var image:Null<Image> = getImage(id);
    if (image == null) return null;
    return openfl.display.BitmapData.fromImage(image);
  }

  public function getSound(id:String):Null<openfl.media.Sound>
  {
    var audioBuffer:Null<AudioBuffer> = getAudioBuffer(id);
    if (audioBuffer == null) return null;
    return openfl.media.Sound.fromAudioBuffer(audioBuffer);
  }
  #end

  public override function getPath(id:String):Null<String>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      return p.file(symbol.modId);
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.getPath(localePath);
      }
      else
      {
          return fallback.getPath(id);
      }
    }

    return null;
  }

  public override function getText(id:String):Null<String>
  {
    var symbol = new IdAndLibrary(id, this);
    var modText = null;
    if (p.check(symbol.modId))
    {
      // Don't worry, getText falls back to calling getBytes.
      modText = super.getText(symbol.modId);
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        modText = fallback.getText(localePath);
      }
      else
      {
        modText = fallback.getText(id);
      }
    }

    if (modText != null)
    {
      modText = p.mergeAndAppendText(id, modText);
    }

    return modText;
  }

  public override function loadBytes(id:String):Future<Bytes>
  {
    var symbol = new IdAndLibrary(id, this);
    var file = p.file(symbol.modId);
    if (p.check(symbol.modId))
    {
      return LimeAsyncHandler.loadBytesFromFileSystem(p.file(symbol.modId), p.fileSystem);
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.loadBytes(localePath);
      }
      else
      {
        return fallback.loadBytes(id);
      }
    }
    return Bytes.loadFromFile('');
  }

  public override function loadFont(id:String):Future<Font>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      var path = getPath(p.file(symbol.modId));
      if (path != null) {
        #if (js && html5)
        return Font.loadFromName(path);
        #else
        return Font.loadFromFile(path);
        #end
      }
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.loadFont(localePath);
      }
      else
      {
        return fallback.loadFont(id);
      }
    }
    #if (js && html5)
    var path = getPath('');
    if (path == null)
    {
      var future:Future<Font> = cast Future.withError(path);
      return future;
    }
    return Font.loadFromName(path);
    #else
    var path = getPath('');
    if (path == null)
    {
      var future:Future<Font> = cast Future.withError(path);
      return future;
    }
    return Font.loadFromFile(path);
    #end
  }

  public override function loadImage(id:String):Future<Image>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      // We load the bytes, then load the file, rather than using Image.loadFromFile,
      // because URLs don't work with MemoryFileSystem.

      var filePath = p.file(symbol.modId);
      var imageFuture = LimeAsyncHandler.loadBytesFromFileSystem(filePath, p.fileSystem).then((bytes:Bytes) -> {
        return Image.loadFromBytes(bytes);
      });

      #if html5
      imageFuture.onComplete((result:Image) -> {
        if (result != null)
        {
          imageCache.set(filePath, result);
        }
      });
      #end

      return imageFuture;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.loadImage(localePath);
      }
      else
      {
        return fallback.loadImage(id);
      }
    }
    return Image.loadFromFile('');
  }

  public override function loadAudioBuffer(id:String):Future<AudioBuffer>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      // We load the bytes, then load the file, rather than using AudioBuffer.loadFromFile,
      // because URLs don't work with MemoryFileSystem.

      var filePath = p.file(symbol.modId);
      var soundFuture = LimeAsyncHandler.loadBytesFromFileSystem(filePath, p.fileSystem).then((bytes:Bytes) ->
      {
        return Future.withValue(AudioBuffer.fromBytes(bytes));
      });

      #if html5
      soundFuture.onComplete((result:AudioBuffer) ->
      {
        if (result != null)
        {
          soundCache.set(filePath, result);
        }
      });
      #end

      return soundFuture;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.loadAudioBuffer(localePath);
      }
      else
      {
        return fallback.loadAudioBuffer(id);
      }
    }
    return AudioBuffer.loadFromFile('');
  }

  #if openfl
  public function loadBitmapData(id:String):Future<openfl.display.BitmapData>
  {
    return loadImage(id).then((image) -> {
      return Future.withValue(openfl.display.BitmapData.fromImage(image));
    });
  }

  public function loadSound(id:String):Future<openfl.media.Sound>
  {
    return loadAudioBuffer(id).then((audioBuffer) -> {
      return Future.withValue(openfl.media.Sound.fromAudioBuffer(audioBuffer));
    });
  }
  #end

  public override function loadText(id:String):Future<String>
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      var filePath = p.file(symbol.modId);
      var textFuture = LimeAsyncHandler.loadBytesFromFileSystem(filePath, p.fileSystem).then((bytes:Bytes) -> {
        // Convert the bytes to a string with UTF-8 encoding.
        var modText = bytes.toString();
        if (modText != null)
        {
          modText = p.mergeAndAppendText(id, modText);
        }
        return Future.withValue(modText);
      });

      return textFuture;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);

      var base:Future<String> = (localePath != null && fallbackExists(localePath)) ? fallback.loadText(localePath) : fallback.loadText(id);
      return base.then((text) -> {
        return Future.withValue(p.mergeAndAppendText(id, text ?? ''));
      });
    }
    var request = new HTTPRequest<String>();
    return request.load('');
  }

  public override function isLocal(id:String, assetType:String):Bool
  {
    var symbol = new IdAndLibrary(id, this);
    if (p.check(symbol.modId))
    {
      return true;
    }
    else if ((fallback != null))
    {
      var localePath:Null<String> = p.fileLocale(id);
      if (localePath != null && fallbackExists(localePath))
      {
        return fallback.isLocal(localePath, assetType);
      }
      else
      {
        return fallback.isLocal(id, assetType);
      }
    }
    return false;
  }

  public override function list(requestedType:String):Array<String>
  {
    var polyType = limeToPoly(cast requestedType);
    var fallbackList:Array<String> = (fallback != null) ? fallback.list(requestedType) : [];
    var limeType:Null<AssetType> = requestedType != null ? cast(requestedType, AssetType) : null;

    // orderedItems keeps the order, but lookups are VERY slow.
    var orderedItems:Array<String> = [];
    // uniqueItems keeps lookups fast, but doesn't keep assets sorted by mod load order.
    var uniqueItems:Set<String> = Set.createString();

    var addItem = (path:String) -> {
      if (uniqueItems.add(path)) orderedItems.push(path);
    };

    var libraryItems = p.typeLibraries.get(libraryId) ?? [];
    for (id in libraryItems)
    {
      // Skip ignored files.
      if (p.isAssetExcluded(id)) continue;

      // Skip append/merge files.
      if (Util.isMergeOrAppend(id)) continue;

      #if firetongue
      if (id.startsWith(p.localeAssetPrefix))
      {
        var assetId = Util.stripPathPrefix(id, p.localeAssetPrefix);
        if (id.startsWith(p.assetPrefix)) assetId = p.prependAssetsPrefix(assetId);
        var symbol = new IdAndLibrary(assetId, this);
        // Skip entries that aren't part of this library.
        if (!symbol.exists())
        {
          continue;
        }
        addItem(symbol.modId);
      }
      else
      #end
      // p.type(id) == requestedType is quicker than exists()!
      if (limeType == null || p.assetTypes.get(id) == polyType)
      {
        var assetId = p.prependAssetsPrefix(id);
        var symbol = new IdAndLibrary(assetId, this);
        // Skip entries that aren't part of this library.
        if (!symbol.exists())
        {
          continue;
        }
        addItem(symbol.modId);
      }
    }

    // Properly handle FireTongue assets.
    // We want to:
    // - Exclude any assets not in the current locale.
    // - Include any assets in the current locale's asset folder as though they were in the root asset folder.
    // - Include other assets (such as FireTongue data files) as though they were in the locale folder.
    // NOTE: We don't need to query exists(id, type) here because otherwise fallbackList wouldn't include it.
    for (fallbackId in fallbackList)
    {
      #if firetongue
      if (p.rawTongueDirectory != null && fallbackId.startsWith(p.rawTongueDirectory))
      {
        // Localized file (example: assets/locales/en-US/...)
        if (fallbackId.startsWith(p.localeAssetPrefix))
        {
          // Localized asset file in CURRENT locale! (example: assets/locales/en-US/assets/...)
          if (requestedType == null || fallbackExists(fallbackId, limeType))
          {
            // The asset in the current locale should 'silently' override the default.
            // We should register this with the locale path prefix removed.
            var assetId = Util.stripPathPrefix(fallbackId, p.localeAssetPrefix);
            if (fallbackId.startsWith(p.assetPrefix)) assetId = p.prependAssetsPrefix(assetId);
            var symbol = new IdAndLibrary(assetId, this);
            addItem(symbol.modId);
          }
        }
        else
        {
          // Localized FireTongue data file, or asset file in other locale! (example: assets/locales/en-US/data.tsv)
          var assetId = fallbackId;
          var symbol = new IdAndLibrary(assetId, this);
          // The asset in other locales should be added to the list normally.
          addItem(symbol.modId);
        }
      }
      else
      {
        // Unlocalized asset. Handle the original path.
        var assetId = fallbackId;
        var symbol = new IdAndLibrary(assetId, this);
        addItem(symbol.modId);
      }
      #else
      // Unlocalized asset. Handle the original path.
      var assetId = fallbackId;
      var symbol = new IdAndLibrary(assetId, this);
      addItem(symbol.modId);
      #end
    }

    return orderedItems;
  }

  public override function load():Future<LimeAssetLibrary>
  {
    return super.load();
  }
}

/**
 * Mostly copied from lime._internal.backend.native.NativeHTTPRequest.
 * https://github.com/openfl/lime/blob/develop/src/lime/_internal/backend/native/NativeHTTPRequest.hx#L285
 */
class LimeAsyncHandler
{
  private static var localThreadPool:ThreadPool;

  @:haxe.warning('-WDeprecated')
  static function initThreadPool()
  {
    if (localThreadPool == null)
    {
      localThreadPool = new ThreadPool(0, 1);
      localThreadPool.doWork.add(localThreadPool_doWork);
      localThreadPool.onProgress.add(localThreadPool_onProgress);
      localThreadPool.onComplete.add(localThreadPool_onComplete);
      localThreadPool.onError.add(localThreadPool_onError);
    }
  }

  /**
   * Tell the thread pool to asynchronously load the bytes at the given path from the given file system.
   * @param path The string path to load the bytes from.
   * @param fileSystem The IFilesystem to use when loading the bytes.
   * @return A future promising that the bytes will be made available when the task is complete.
   */
  public static function loadBytesFromFileSystem(path:String, fileSystem:IFileSystem):Future<Bytes>
  {
    initThreadPool();

    var promise = new lime.app.Promise<Bytes>();

    localThreadPool.queue(
      {
        task: 'loadBytesFromFileSystem',
        path: path,
        fileSystem: fileSystem,
        promise: promise
      });

    return promise.future;
  }

  static function localThreadPool_doWork(state:Dynamic):Void
  {
    var task:String = state.task;
    var path:String = state.path;
    var fileSystem:IFileSystem = state.fileSystem;
    var promise:lime.app.Promise<Bytes> = state.promise;

    switch (task)
    {
      case 'loadBytesFromFileSystem':
        var result:Bytes = fileSystem.getFileBytes(path);
        localThreadPool.sendProgress(
          {
            bytesLoaded: result.length,
            bytesTotal: result.length,
            promise: promise
          });
        localThreadPool.sendComplete(
          {
            result: result,
            promise: promise
          });
        promise.complete(result);
      default:
        localThreadPool.sendError('Invalid task: ' + task);
    }
  }

  static function localThreadPool_onProgress(state:Dynamic):Void
  {
    var promise = state.promise;
    var bytesLoaded = state.bytesLoaded;
    var bytesTotal = state.bytesTotal;
    if (promise.isComplete || promise.isError) return;
    promise.progress(bytesLoaded, bytesTotal);
  }

  static function localThreadPool_onError(state:Dynamic):Void
  {
    var promise = state.promise;
    var error = state.error;
    promise.error(error);
  }

  static function localThreadPool_onComplete(state:Dynamic):Void
  {
    var promise = state.promise;
    var result = state.result;
    if (promise.isError || result == null) return;
    promise.complete(result);
  }
}

/**
 * An asset library which redirects all requests to another folder.
 */
@:access(lime.utils.AssetLibrary)
class LimeCoreLibrary extends LimeAssetLibrary
{
  /**
   * The relative path that this library's assets are located in.
   */
  public final redirectPath:String;

  /**
   * Cache the list of files in the core asset redirect.
   * Updated when `Polymod.init()` destroys and recreates the LimeCoreLibrary.
   */
  var redirectFiles:Array<String> = [];

  var redirectFilePaths:Set<String> = Set.createString();

  var backend:LimeBackend;
  var polymodLibrary(get, null):PolymodAssetLibrary;

  function get_polymodLibrary():PolymodAssetLibrary
  {
    return backend.polymodLibrary;
  }

  var fallback:Null<LimeAssetLibrary>;

  var pathPrefix:String;
  var libraryId:String;

  #if html5
  /**
   * Preload images on HTML5 to allow images to be loaded synchronously.
   * This doesn't break mods
   */
  var imageCache:Map<String, lime.graphics.Image>;
  #end

  public function new(backend:LimeBackend, fallback:LimeAssetLibrary, redirectPath:String, pathPrefix:String, libraryId:String)
  {
    super();
    this.backend = backend;
    this.fallback = fallback;
    this.redirectPath = redirectPath;
    this.pathPrefix = pathPrefix;
    this.libraryId = libraryId;

    this.redirectFiles = polymodLibrary.initRedirectPath(libraryId, redirectPath, pathPrefix);
    var redirectRoot:String = Util.pathJoin(redirectPath, pathPrefix);
    for (file in redirectFiles)
    {
      redirectFilePaths.add(Util.pathJoin(redirectRoot, file));
    }
  }

  function fallbackExists(id:String, ?type:String) {
    // Null safety in Lime please?
    @:nullSafety(Off)
    return fallback != null && fallback.exists(id, type);
  }

  function buildRedirectId(id:String):String
  {
    var baseId = if (pathPrefix == '')
    {
      if (libraryId != 'default')
      {
        polymodLibrary.stripAssetsPrefix(id);
      }
      else
      {
        polymodLibrary.stripAssetsPrefix(id);
      }
    }
    else
    {
      var strippedId = Util.stripPathPrefix(polymodLibrary.stripAssetsPrefix(id), pathPrefix);
      Util.pathJoin(pathPrefix, strippedId);
    }

    return Util.pathJoin(redirectPath, baseId);
  }

  public override function exists(id:String, type:String):Bool
  {
    if (id == null) return false;

    // TODO: No `type` check here?
    var redirectId:String = buildRedirectId(id);
    if (redirectFilePaths.exists(redirectId)) return true;
    if (polymodLibrary.fileSystem.exists(redirectId)) return true;

    return fallbackExists(id, type);
  }

  public override function getAsset(id:String, type:String):Dynamic
  {
    // Calls one of the other get* functions.
    return super.getAsset(id, type);
  }

  public override function getAudioBuffer(id:String):AudioBuffer
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var buffer:AudioBuffer = AudioBuffer.fromFile(redirectId);

      if (buffer == null)
      {
        buffer = AudioBuffer.fromBytes(polymodLibrary.fileSystem.getFileBytes(redirectId));
      }

      return buffer;
    }
    return fallback.getAudioBuffer(id);
  }

  public override function getBytes(id:String):Bytes
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      return polymodLibrary.fileSystem.getFileBytes(redirectId);
    }
    return fallback.getBytes(id);
  }

  public override function getFont(id:String):Font
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var font = #if openfl OpenFLFont #else Font #end.fromFile(redirectId);

      if (font == null)
      {
        font = #if openfl OpenFLFont #else Font #end.fromBytes(polymodLibrary.fileSystem.getFileBytes(redirectId));
      }
      #if openfl
      @:privateAccess if (!OpenFLFont.__fontByName.exists(font.name)) OpenFLFont.registerFont(font);
      #end
    }

    return fallback.getFont(id);
  }

  public override function getImage(id:String):Image
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var image:Image = Image.fromFile(redirectId);

      if (image == null)
      {
        image = Image.fromBytes(polymodLibrary.fileSystem.getFileBytes(redirectId));
      }

      return image;
    }
    return fallback.getImage(id);
  }

  public override function getText(id:String):String
  {
    // super.getText() just uses getBytes().
    return super.getText(id);
  }

  public override function getPath(id:String):String
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      return redirectId;
    }
    return fallback.getPath(id);
  }

  public override function isLocal(id:String, type:String):Bool
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      return true;
    }
    return fallback.isLocal(id, type);
  }

  public override function loadBytes(id:String):Future<Bytes>
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      #if html5
      return polymodLibrary.fileSystem.loadFileBytes(redirectId);
      #else
      return Bytes.loadFromFile(redirectId);
      #end
    }

    return fallback.loadBytes(id);
  }

  public override function loadFont(id:String):Future<Font>
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      #if (js && html5)
      return Font.loadFromName(redirectId);
      #else
      return Font.loadFromFile(redirectId);
      #end
    }

    return fallback.loadFont(id);
  }

  public override function loadImage(id:String):Future<Image>
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var bytesFuture = polymodLibrary.fileSystem.loadFileBytes(redirectId);
      var imageFuture = bytesFuture.then((bytes:Bytes) -> {
        return Image.loadFromBytes(bytes);
      });
      return imageFuture;
    }

    return fallback.loadImage(id);
  }

  public override function loadAudioBuffer(id:String)
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var bytesFuture = polymodLibrary.fileSystem.loadFileBytes(redirectId);
      var audioBufferFuture = bytesFuture.then((bytes:Bytes) -> {
        return Future.withValue(AudioBuffer.fromBytes(bytes));
      });
      return audioBufferFuture;
    }

    return fallback.loadAudioBuffer(id);
  }

  public override function loadText(id:String):Future<String>
  {
    var redirectId:String = buildRedirectId(id);
    if (polymodLibrary.fileSystem.exists(redirectId))
    {
      var bytesFuture = polymodLibrary.fileSystem.loadFileBytes(redirectId);
      var textFuture = bytesFuture.then((bytes:Bytes) -> {
        return Future.withValue(bytes.toString());
      });
      return textFuture;
    }

    return fallback.loadText(id);
  }

  public override function list(type:String):Array<String>
  {
    var fallbackList = (fallback != null) ? fallback.list(type) : [];

    var requestedType:Null<AssetType> = type != null ? cast(type, AssetType) : null;

    // orderedItems keeps the order, but lookups are VERY slow.
    var orderedItems:Array<String> = [];
    // uniqueItems keeps lookups fast, but doesn't keep assets sorted by mod load order.
    var uniqueItems:Set<String> = Set.createString();

    var addItem = (path:String) -> {
      if (uniqueItems.add(path)) orderedItems.push(path);
    };

    for (id in fallbackList)
    {
      addItem(id);
    }

    // Track newly added files that exist in the redirect path that aren't in the manifest.
    for (id in this.redirectFiles)
    {
      var basePath = polymodLibrary.stripAssetsPrefix(id);
      var prefixedId:String = polymodLibrary.prependAssetsPrefix(basePath);

      // Exclude files in the `ignoredFiles` list.
      if (polymodLibrary.isAssetExcluded(basePath)) continue;

      addItem(prefixedId);
    }

    return orderedItems;
  }

  public override function load():Future<LimeAssetLibrary>
  {
    return super.load();
  }
}

/**
 * This helper class helps me deal with all the path nonsense of custom asset library asset calls
 * e.g. asking library 'foo' for 'bar.png' will result in:
 *   id = 'foo:bar.png'
 *   lib = 'foo'
 *   library = the 'foo' library
 *   nakedId = 'bar.png'
 *   modId = 'foo/bar.png' (assuming 'foo' is the mod path prefix for the 'foo' library)
 *   fallbackId = 'foo:bar.png'
 */
private class IdAndLibrary
{
  public var library(default, null):LimeModLibrary;
  public var lib(default, null):String;
  public var modId(default, null):String;
  public var nakedId(default, null):String;
  public var fallbackId(default, null):String;

  public var fullId(get, never):String;

  function get_fullId():String
  {
    if (lib == null || lib == 'default' || lib == '')
    {
      return modId;
    }
    return '${lib}:$nakedId';
  }

  public inline function new(id:String, ?libs:Map<String, LimeModLibrary>, ?l:LimeModLibrary)
  {
    fallbackId = id;
    var colonIndex = id.indexOf(':');
    lib = id.substring(0, colonIndex);
    nakedId = id.substring(colonIndex + 1);
    if (l != null)
    {
      library = l;
      if (lib == '' || lib == null)
      {
        lib = library.libraryId ?? 'default';
      }
    }
    else if (libs != null)
    {
      if (lib == '' || lib == null)
      {
        lib = 'default';
      }
      library = libs.get(lib);
    }
    modId = nakedId;
  }

  /**
   * Query the library of this asset path for whether the asset exists.
   *
   * @return `true` if the asset exists.
   */
  public function exists():Bool
  {
    return this.library.exists(this.modId, null);
  }
}
#end
#end
