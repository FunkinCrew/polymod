import haxe.io.Bytes;
import polymod.hscript.ScriptRunner;
import polymod.hscript.ScriptRunner.Script;
import polymod.hscript._internal.Expr.Error;
import polymod.Polymod;
import polymod.fs.MemoryFileSystem;
import tests.ScriptedStage;

class TestMain
{
  static var passed:Int = 0;
  static var failed:Array<String> = [];

  static function main():Void
  {
    run("expression precedence", testExpressionPrecedence);
    run("host context variables", testHostContextVariables);
    run("script functions", testScriptFunctions);
    run("closures", testClosures);
    run("control flow", testControlFlow);
    run('catch', testCatch);
    run("array indexing", testArrayIndexing);
    run("truthiness", testTruthiness);
    run("invalid syntax", testInvalidSyntax);
    run("script asset loading and cache", testScriptAssetLoading);
    run("HScriptedClass integration", testScriptedClass);

    println('$passed/${passed + failed.length} tests passed');

    if (failed.length > 0)
    {
      for (failure in failed)
      {
        println('FAIL: $failure');
      }
      exitWithFailure();
    }
  }

  static function run(name:String, test:Void->Void):Void
  {
    try
    {
      test();
      passed++;
      println('PASS: $name');
    }
    catch (error:Dynamic)
    {
      var stack = haxe.CallStack.toString(haxe.CallStack.exceptionStack());
      failed.push('$name: ${Std.string(error)}\n$stack');
    }
  }

  static function testExpressionPrecedence():Void
  {
    assertEquals(7, executeFixture("precedence.hxs"));
  }

  static function testHostContextVariables():Void
  {
    var script = new Script("score * multiplier");
    script.set("score", 6);
    script.set("multiplier", 7);

    assertEquals(42, script.execute().script_result);
  }

  static function testScriptFunctions():Void
  {
    var script = new Script(readFixture("functions.hxs"));
    script.set("input", 6);
    assertEquals(720, script.execute().script_result);
  }

  static function testClosures():Void
  {
    assertEquals(12, executeFixture("closures.hxs"));
  }

  static function testCatch():Void
  {
    assertEquals('boom', execute("var r = ''; try { throw 'boom'; } catch (e) { r = e.message; } r;"));
    assertEquals('boom', execute("var r = ''; try { throw 'boom'; } catch (e:Dynamic) { r = e; } r;"));
    assertEquals('boom', execute("var r = ''; try { throw 'boom'; } catch (e:String) { r = e; } r;"));
    assertEquals('ok', execute("var r = 'ok'; try { r; } catch (e) { r = 'caught'; } r;"));
  }

  static function testControlFlow():Void
  {
    assertEquals(18, executeFixture("control_flow.hxs"));
  }

  static function testArrayIndexing():Void
  {
    assertEquals(7, executeFixture("array_indexing.hxs"));
  }

  static function testTruthiness():Void
  {
    assertEquals("if:FFFFFT not:TTTTTF ternary:FFFFFT and:FFFFFT or:FFFFFT", executeFixture("truthiness.hxs"));
  }

  static function testInvalidSyntax():Void
  {
    var threw = false;
    try
    {
      executeFixture("invalid_syntax.hxs");
    }
    catch (error:Error)
    {
      threw = true;
    }

    assertTrue(threw, "Invalid script syntax should throw during parsing");
  }

  static function testScriptAssetLoading():Void
  {
    ScriptRunner.clearScripts();
    var loadCount:Int = 0;
    var assetExists:Bool = true;
    var assetHandler =
    {
      exists: function(path:String, library:Dynamic):Bool {
        return assetExists;
      },
      getText: function(path:String):String {
        loadCount++;
        return "40 + 2";
      }
    };

    var firstRunner = new ScriptRunner();
    var script = firstRunner.get("cached-test", assetHandler);
    assertTrue(script != null, "Existing script asset should load");
    if (script != null) assertEquals(42, script.execute().script_result);
    assertEquals(1, loadCount);

    var secondRunner = new ScriptRunner();
    var cachedScript = secondRunner.get("cached-test", null);
    assertTrue(cachedScript != null, "Loaded scripts should be shared across runners");
    if (cachedScript != null) assertEquals(42, cachedScript.execute().script_result);
    assertEquals(1, loadCount);

    ScriptRunner.clearScripts();
    var reloadedScript = secondRunner.get("cached-test", assetHandler);
    assertTrue(reloadedScript != null, "Cleared scripts should load again");
    assertEquals(2, loadCount);

    ScriptRunner.clearScripts();
    assetExists = false;
    assertEquals(null, secondRunner.get("missing-test", assetHandler));
    assertEquals(2, loadCount);
    ScriptRunner.clearScripts();
  }

  static function testScriptedClass():Void
  {
    // Keep the test extension classes in the typed compilation set so they're not excluded by DCE.
    // This also tests the default static extension functionality.
    Polymod.addDefaultUsing(tests.ArrayTools);
    Polymod.addDefaultUsing(tests.MapTools);

    var fileSystem = new MemoryFileSystem({modRoot: "mods"});
    addModFile(fileSystem, "mods/script-tests/_polymod_meta.json",
      '{"title":"Script tests","description":"HScriptedClass test fixtures","author":"Polymod","api_version":"0.1.0","mod_version":"1.0.0"}');
    addModFile(fileSystem, "mods/script-tests/_polymod_icon.png", "");
    addFixture(fileSystem, "mods/script-tests/data/BasicStage.hxc", "BasicStage.hxc");
    addFixture(fileSystem, "mods/script-tests/data/AdvancedStage.hxc", "AdvancedStage.hxc");
    addFixture(fileSystem, "mods/script-tests/data/InvalidStage.hxc", "InvalidStage.hxc");

    var polymodErrors:Array<String> = [];
    var previousErrorCallback = Polymod.onError;
    Polymod.init({
      modRoot: "mods",
      dirs: ["script-tests"],
      framework: CUSTOM,
      customBackend: tests.TestBackend,
      customFilesystem: fileSystem,
      useScriptedClasses: false,
      skipDependencyChecks: true,
      errorCallback: function(error) {
        if (error.severity == ERROR) polymodErrors.push(error.message);
      }
    });

    try
    {
      var registrations = Polymod.registerAllScriptClasses();
      var failedRegistrations = [for (path => success in registrations) if (!success) path];
      assertEquals(1, failedRegistrations.length);
      assertTrue(failedRegistrations[0].indexOf("InvalidStage.hxc") != -1, "Invalid class fixture should be reported as a failed registration");
      assertTrue(contains(polymodErrors, "InvalidStage.hxc"), "Parse errors should be reported to the Polymod callback");

      var scriptClasses = ScriptedStage.listScriptClasses();
      assertEquals(2, scriptClasses.length);
      assertTrue(scriptClasses.indexOf("tests.BasicStage") != -1, "Script class should be registered");
      assertTrue(scriptClasses.indexOf("tests.AdvancedStage") != -1, "Derived script class should be registered");

      var stage = ScriptedStage.scriptInit("tests.BasicStage", "test-stage");
      assertTrue(stage != null, "Script class should instantiate");
      if (stage == null) throw "Script class instantiation unexpectedly returned null";

      assertEquals("test-stage", stage.stageId);
      assertEquals("scripted", stage.name);
      assertEquals(6, stage.update(3));
      assertEquals(3, stage.count);
      assertEquals("tests.BasicStage", Reflect.callMethod(stage, Reflect.field(stage, "getScriptClassName"), []));

      var scriptCall = Reflect.field(stage, "scriptCall");
      assertTrue(Reflect.isFunction(scriptCall), "Generated scriptCall bridge should exist");
      assertEquals(7, Reflect.callMethod(stage, scriptCall, ["addScriptOnly", [2]]));
      assertEquals("first,second:value:more", Reflect.callMethod(stage, scriptCall, ["testUsingExtensions", []]));

      var scriptGet = Reflect.field(stage, "scriptGet");
      var scriptSet = Reflect.field(stage, "scriptSet");
      var scriptHas = Reflect.field(stage, "scriptHas");
      assertTrue(Reflect.isFunction(scriptGet), "Generated scriptGet bridge should exist");
      assertTrue(Reflect.isFunction(scriptSet), "Generated scriptSet bridge should exist");
      assertTrue(Reflect.isFunction(scriptHas), "Generated scriptHas bridge should exist");
      assertEquals(true, Reflect.callMethod(stage, scriptHas, ["scriptValue"]));
      assertEquals(false, Reflect.callMethod(stage, scriptHas, ["missingField"]));
      assertEquals(7, Reflect.callMethod(stage, scriptGet, ["scriptValue"]));
      Reflect.callMethod(stage, scriptSet, ["scriptValue", 20]);
      assertEquals(22, Reflect.callMethod(stage, scriptCall, ["addScriptOnly", [2]]));

      assertEquals(10, ScriptedStage.scriptStaticGet("tests.BasicStage", "staticValue"));
      assertEquals(true, ScriptedStage.scriptStaticHas("tests.BasicStage", "staticValue"));
      assertEquals(true, ScriptedStage.scriptStaticHasFunc("tests.BasicStage", "addStatic"));
      assertEquals(42, ScriptedStage.scriptStaticCall("tests.BasicStage", "addStatic", [2]));
      ScriptedStage.scriptStaticSet("tests.BasicStage", "staticValue", 20);
      assertEquals(20, ScriptedStage.scriptStaticGet("tests.BasicStage", "staticValue"));

      var advancedStage = ScriptedStage.scriptInit("tests.AdvancedStage", "advanced-stage");
      assertTrue(advancedStage != null, "Derived script class should instantiate");
      if (advancedStage != null)
      {
        assertEquals("advanced-stage", advancedStage.stageId);
        assertEquals("scripted", advancedStage.name);
        assertEquals(7, advancedStage.update(3));
        assertEquals(3, advancedStage.count);
        var inheritedScriptCall = Reflect.field(advancedStage, "scriptCall");
        assertEquals(7, Reflect.callMethod(advancedStage, inheritedScriptCall, ["addScriptOnly", [2]]));
      }

      var missingStage = ScriptedStage.scriptInit("tests.DoesNotExist", "missing-stage");
      assertEquals(null, missingStage);
      assertTrue(contains(polymodErrors, "tests.DoesNotExist"), "Failed instantiation should be reported to the Polymod callback");
      assertEquals(2, polymodErrors.length);

      Polymod.clearScripts();
      assertEquals(0, ScriptedStage.listScriptClasses().length);
      Polymod.registerAllScriptClasses();
      assertTrue(ScriptedStage.listScriptClasses().indexOf("tests.BasicStage") != -1, "Script classes should register again after clearing");
      Polymod.clearScripts();
      Polymod.onError = previousErrorCallback;
    }
    catch (error:Dynamic)
    {
      Polymod.clearScripts();
      Polymod.onError = previousErrorCallback;
      throw error;
    }
  }

  static function addModFile(fileSystem:MemoryFileSystem, path:String, content:String):Void
  {
    fileSystem.addFileBytes(path, Bytes.ofString(content));
  }

  static function execute(code:String):Dynamic
  {
    return new Script(code).execute().script_result;
  }

  static function executeFixture(name:String):Dynamic
  {
    return execute(readFixture(name));
  }

  static function readFixture(name:String):String
  {
    var path:String = '../tests/fixtures/hscript/$name';
    #if js
    // The JS suite runs under Node.js, which has no `sys` API.
    return js.Lib.require('fs').readFileSync(path, 'utf8');
    #else
    return sys.io.File.getContent(path);
    #end
  }

  static function println(line:String):Void
  {
    #if js
    js.Syntax.code('console.log({0})', line);
    #else
    Sys.println(line);
    #end
  }

  static function exitWithFailure():Void
  {
    #if js
    // Let Node.js exit normally so pending output is flushed.
    js.Syntax.code('process.exitCode = 1');
    #else
    Sys.exit(1);
    #end
  }

  static function addFixture(fileSystem:MemoryFileSystem, path:String, fixtureName:String):Void
  {
    addModFile(fileSystem, path, readFixture(fixtureName));
  }

  static function contains(values:Array<String>, text:String):Bool
  {
    for (value in values)
    {
      if (value.indexOf(text) != -1) return true;
    }
    return false;
  }

  static function assertEquals(expected:Dynamic, actual:Dynamic):Void
  {
    if (expected != actual)
    {
      throw 'Expected ${Std.string(expected)}, got ${Std.string(actual)}';
    }
  }

  static function assertTrue(value:Bool, message:String):Void
  {
    if (!value)
    {
      throw message;
    }
  }
}
