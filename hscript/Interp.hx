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

/*
 * YoshiCrafter Engine fixes:
 * - Added Error handler
 * - Added Imports
 * - Added @:bypassAccessor
 */
package hscript;

import hscript.utils.TypeListRegistry;
import haxe.Exception;
import haxe.ds.StringMap;
import haxe.ds.ObjectMap;
import hscript.HEnum.HEnumValue;
import hscript.HEnum.EnumTools;
import hscript.HEnum.EnumValueTools;
import hscript.utils.ErrorTools;
import haxe.CallStack;
import hscript.utils.UsingHandler;
import hscript.utils.UnsafeReflect;
import haxe.PosInfos;
import hscript.Expr;
import haxe.Constraints.IMap;

using StringTools;
using hscript.utils.FieldsUtil;

private enum Stop {
	SBreak;
	SContinue;
	SReturn;
}

/** How a statement ended, loops and functions reset it. **/
private enum abstract Flow(Int) {
	var FNone;
	var FBreak;
	var FContinue;
	var FReturn;
}

enum abstract ScriptObjectType(UInt8) {
	var SClass;
	var SObject;
	var SStaticClass;
	var SCustomClass; // custom classes
	var SBehaviourClass; // hget and hset
	var SAccessBehaviourObject; // hget and hset with __allowSetGet
	var SNull;
}

enum abstract VarLocation(UInt8) {
	var VGlobal;
	var VPublic;
	var VStatic;
	var VScriptObject;
	var VScriptObjectGetter;
	var VCustomClass;
	var VCustomClassBypass;
	var VBehaviourClass;
	var VAccessBehaviour;
	var VAccessBehaviourBypass;
	var VClassStatic;
	var VNotFound;
}

@:structInit
class DeclaredVar {
	public var r:Dynamic;
	public var depth:Int;
	public var isFinal:Bool;
}

@:structInit
class RedeclaredVar {
	public var n:String;
	public var old:DeclaredVar;
	public var depth:Int;
}

@:access(hscript.CustomClass)
@:access(hscript.CustomClassHandler)
@:access(hscript.SScript)
@:analyzer(optimize, local_dce, fusion, user_var_fusion)
class Interp {
	private static final _EMPTY_ARGS:Array<Dynamic> = [];
	private var hasScriptObject(default, null):Bool = false;
	private var _scriptObjectType(default, null):ScriptObjectType = SNull;

	/** The custom class whose static fields this instance's code reads and writes. **/
	var __staticOwner:CustomClassHandler = null;

	private var __instanceFields:Map<String, Bool>;

	/**
	 * Cache of `"__metas_" + fieldName`.
	 *
	 * `get()` and `set()` probe for a `__metas_<field>` field to honour `@:deprecated` / `@:const`.
	 * Building that name inline meant one String allocation on every script field read and, through
	 * `fcall()`, on every script method call - i.e. several per expression, every frame, for any
	 * modchart. The name only depends on the field, so resolve it once.
	 */
	private static var __metaFieldNames:Map<String, String> = new Map();

	static inline function metaFieldName(f:String):String {
		var name:String = __metaFieldNames.get(f);
		if (name == null) {
			name = "__metas_" + f;
			__metaFieldNames.set(f, name);
		}
		return name;
	}

	public var scriptObject(default, set):Dynamic;
	public function set_scriptObject(v:Dynamic) {
		if(__instanceFields == null && v != null) __instanceFields = [];
		switch(Type.typeof(v)) {
			case TClass(c): // Class Access
				__instanceFields.clear();
				__instanceFields.setFields(Type.getInstanceFields(c));
				if(v is IHScriptCustomClassBehaviour) {
					var classFields:Array<String> = cast(v, IHScriptCustomClassBehaviour).__class__fields;
					if(classFields != null)
						__instanceFields.setFields(classFields);
					inCustomClass = true;
					_scriptObjectType = SCustomClass;
				} else if(v is IHScriptCustomAccessBehaviour) {
					_scriptObjectType = SAccessBehaviourObject;
				} else if(v is IHScriptCustomBehaviour) {
					_scriptObjectType = SBehaviourClass;
				} else {
					_scriptObjectType = SClass;
				}
			case TObject: // Object Access or Static Class Access
				var cls = Type.getClass(v);
				switch(Type.typeof(cls)) {
					case TClass(c): // Static Class Access
						__instanceFields.clear();
						__instanceFields.setFields(Type.getInstanceFields(c));
						_scriptObjectType = SStaticClass;
					default: // Object Access
						__instanceFields.setFields(Reflect.fields(v));
						_scriptObjectType = SObject;
				}
			default: // Null or other
				__instanceFields?.clear();
				_scriptObjectType = SNull;
		}
		hasScriptObject = v != null;
		return scriptObject = v;
	}

	var inCustomClass(default, null):Bool = false;

	var __customClass(get, never):CustomClass;
	private function get___customClass():CustomClass
		return inCustomClass ? cast scriptObject : null;

	public var errorHandler:Error->Void;
	public var warnHandler:Error->Void;
	// TODO: set this callback as a Global Resolver
	/**
	 * Custom Import resolver. It's called when an import couldn't be resolved.
	 */
	public var importFailedCallback:Array<String>->Null<String>->?Bool->Bool;

	public var customClasses:Map<String, CustomClassHandler>;
	public var variables:Map<String, Dynamic>;
	public var publicVariables:Map<String, Dynamic>;
	// TODO: maybe turn this completely static
	public var staticVariables:Map<String, Dynamic>;

	// warning can be null
	public var locals:Map<String, DeclaredVar>;

	var depth:Int = 0;
	var blockDepth:Int = 1; // nesting level of `{ }` blocks; >1 means inside a nested block (not top-level)
	var inTry:Bool;
	var declared:Array<RedeclaredVar>;
	var returnValue:Dynamic;
	var localsPool:Array<Map<String, DeclaredVar>> = [];
	var __bodyHasFnCache:Map<Expr, Bool> = [];

	var isBypassAccessor:Bool = false;
	var setAlias:Null<String> = null; // Custom Class import alias
	var beforeAlias:Null<String> = null;

	public var importEnabled:Bool = true;
	public var allowStaticImports:Bool = true;

	public var allowStaticVariables:Bool = false;
	public var allowPublicVariables:Bool = false;
	#if !hscriptNoWildcardImports
	public var allowWildcardImports:Bool = true;
	#end

	@:deprecated("refer to 'hscript.Config.IMPORT_BLACKLIST'")
	public var importBlocklist(get, never):Array<String>;
	private inline function get_importBlocklist():Array<String> {
		return Config.IMPORT_BLACKLIST;
	}

	/**
	 * Script specific import blacklist
	**/
	@:unreflective
	public var localImportBlacklist:Array<String>;

	private function isBlocked(className:String):Bool {
		for (blocked in Config.IMPORT_BLACKLIST)
			if (className == blocked || className.startsWith(blocked + "."))
				return true;

		if (localImportBlacklist != null)
			for (blocked in localImportBlacklist)
				if (className == blocked || className.startsWith(blocked + "."))
					return true;

		return false;
	}

	var usingHandler:UsingHandler;
	
	var script:SScript;
	public var specialObject:{obj:Dynamic, ?includeFunctions:Bool, ?exclusions:Array<String>} = {obj: null, includeFunctions: null, exclusions: null};

	public inline function setScr(s:SScript) {
		script = s;
	}
	// TODO: separate cache into a class
	var varLocationCache:Map<String, VarLocation> = [];
	/** Caches Type.resolveClass/resolveEnum results for VNotFound identifiers. Classes don't change at runtime, so this is safe to keep. **/
	var __typeResolveCache:Map<String, Dynamic> = [];
	var __fieldPathCache:Map<Expr, {path:String, fullPath:String}> = [];
	var __fieldTypeCache:Map<String, Dynamic> = [];
	public var cacheValid(default, set):Bool = true;
	function set_cacheValid(valid:Bool):Bool {
		return cacheValid = valid;
	}

	#if hscriptPos
	var curExpr:Expr;
	#end

	/** The values of every `enum abstract`, a `case` can have them without the name of the type. **/
	var abstractValues:Map<String, Dynamic> = [];
	/** The `static var` of functions, by where they are in the script. **/
	var staticLocals:ObjectMap<Dynamic, DeclaredVar> = new ObjectMap();
	/** If this runs the fields of a custom class. **/
	var isClassBody:Bool = false;

	/** The text of the script, to show the line of an error. **/
	var source(default, null):Null<String>;
	var hasSource:Bool = false;

	/** Functions of an older text can still run, so the line can't be shown with more than one. **/
	public function addSource(text:String):Void {
		source = hasSource && source != text ? null : text;
		hasSource = true;
	}

	/** Runs the code of a class that was declared by `owner`. **/
	function joinScript(owner:Interp):Void {
		source = owner.source;
		hasSource = owner.hasSource;
		abstractValues = owner.abstractValues;
		staticLocals = owner.staticLocals;
		isClassBody = true;
	}

	public function new() {
		locals = new Map();
		declared = [];
		resetVariables();
	}

	private function resetVariables():Void {
		customClasses = new Map<String, CustomClassHandler>();
		variables = new Map<String, Dynamic>();
		publicVariables = new Map<String, Dynamic>();
		staticVariables = new Map<String, Dynamic>();

		usingHandler = new UsingHandler();
		
		// use those as constants rather than custom variables
		// it will reduce the lookup overhead if passed directly
		variables.set("null", null);
		variables.set("true", true);
		variables.set("false", false);
		variables.set("trace", Reflect.makeVarArgs(function(el) {
			var inf = posInfos();
			var v = el.shift();
			if (el.length > 0)
				inf.customParams = el;
			haxe.Log.trace(Std.string(v), inf);
		}));
	}

	/** Releases resources and clear memory **/
	public function dispose() {
		locals.clear();
		declared.resize(0);
		variables.clear();
		customClasses.clear();
		usingHandler.clear();
		invalidateCache();
		scriptObject = null;
	}

	public function posInfos():PosInfos {
		#if hscriptPos
		if (curExpr != null)
			return cast {fileName: curExpr.origin, lineNumber: curExpr.line};
		#end
		return cast {fileName: "hscript", lineNumber: 0};
	}

	function checkIsType(e1:Expr,e2:Expr): Bool {
		var expr1:Dynamic = expr(e1);

		return switch(Tools.expr(e2))
		{
			case EIdent("Class"):
				Std.isOfType(expr1, Class);
			case EIdent("Map") | EIdent("IMap"):
				Std.isOfType(expr1, IMap);
			case EIdent("Int"):
				Std.isOfType(expr1, Int);
			case EIdent("Float"):
				Std.isOfType(expr1, Float);
			case EIdent("Bool"):
				Std.isOfType(expr1, Bool);
			case EIdent("String"):
				Std.isOfType(expr1, String);
			case EIdent("Dynamic"):
				Std.isOfType(expr1, Dynamic);
			default:
				isInstance(expr1, expr(e2));
		}
	}

	/** Like `Std.isOfType`, but it knows the classes and interfaces of scripts. **/
	static function isInstance(v:Dynamic, type:Dynamic):Bool {
		if (v == null || type == null)
			return false;
		if (type is CustomClassHandler || type is HInterface) {
			var object = getScripted(v);
			return object != null && object.__class.isTypeOf(type);
		}
		if (v is CustomClass)
			v = (cast v:CustomClass).getSuperclass();
		return Std.isOfType(v, type);
	}

	/** The object of a script class, also from the real object it extends. **/
	static function getScripted(v:Dynamic):Null<CustomClass> {
		if (!(v is CustomClass)) {
			if (!(v is IHScriptCustomClassBehaviour))
				return null;
			var interp = (cast v:IHScriptCustomClassBehaviour).__interp;
			v = interp == null ? null : interp.scriptObject;
			if (!(v is CustomClass))
				return null;
		}
		return cast (cast v:CustomClass).getUpperClass();
	}

	/** What `Std` and `Type` do with the classes and enums of scripts, they only know the real ones. **/
	static function callReflection(f:String, args:Array<Dynamic>):Dynamic {
		var a:Dynamic = args[0], b:Dynamic = args[1];
		if (b is CustomClassHandler || b is HInterface) {
			if (f == "isOfType" || f == "is")
				return isInstance(a, b);
			if (f == "downcast")
				return isInstance(a, b) ? getScripted(a) : null;
		}
		if (a is CustomClassHandler) {
			if (f == "createInstance")
				return (cast a:CustomClassHandler).hnew(b == null ? [] : b);
			if (f == "getClassName")
				return (cast a:CustomClassHandler).name;
		}
		if (a is CustomClass && f == "getClass")
			return (cast a:CustomClass).__class;
		if (a is HEnumValue) {
			switch (f) {
				case "enumConstructor": return EnumValueTools.getName(a);
				case "enumIndex": return EnumValueTools.getIndex(a);
				case "enumParameters": return EnumValueTools.getParameters(a);
				case "enumEq": return EnumValueTools.equals(a, b);
				default:
			}
		}
		if (a is HEnum) {
			switch (f) {
				case "getEnumConstructs": return EnumTools.getConstructors(a);
				case "createEnum": return EnumTools.createByName(a, b, args[2]);
				case "createEnumIndex": return EnumTools.createByIndex(a, b, args[2]);
				default:
			}
		}
		return _ASSIGN_FALLBACK;
	}

	public function varExists(name:String):Bool {
		return allowStaticVariables && staticVariables.exists(name) || allowPublicVariables && publicVariables.exists(name) || variables.exists(name);
	}

	/** The script's own top-level variables, the only ones with a depth of 0. **/
	var rootLocals:Map<String, DeclaredVar> = new Map();

	/** The depth for a variable that is never top-level, as a parameter or the variable of a loop. **/
	inline function innerDepth():Int {
		return depth == 0 ? 1 : depth;
	}

	function syncRootLocal(id:String, val:Dynamic):Void {
		if(rootLocals == null) return;
		final l = rootLocals.get(id);
		if(l != null && l.depth == 0 && !(l.r is Property)) {
			l.r = val;
		}
	}

	public function setVar(name:String, v:Dynamic):Void {
		if (allowStaticVariables && staticVariables.exists(name))
			staticVariables.set(name, v);
		else if (allowPublicVariables && publicVariables.exists(name))
			publicVariables.set(name, v);
		else if (variables.exists(name))
			variables.set(name, v);
		else if (setSpecialField(name, v)) {
			// It is one of the special object's, which is where it was read from too
		} else if (allowPublicVariables)
			// Truly new name in a pack that shares public vars: publish it so
			// sibling scripts declaring/reading it later resolve the same value
			// (fixes cross-script assignment made before the `public var` declaration runs).
			publicVariables.set(name, v);
		else
			variables.set(name, v);
	}

	var specialFields:Map<String, Bool>;
	var specialFieldsOf:Dynamic;

	function setSpecialField(name:String, v:Dynamic):Bool {
		final obj:Dynamic = specialObject?.obj;
		if (obj == null || (specialObject.exclusions != null && specialObject.exclusions.contains(name))) return false;

		if (specialFieldsOf != obj) {
			specialFieldsOf = obj;
			specialFields = [];
			final c = Type.getClass(obj);
			specialFields.setFields(c != null ? Type.getInstanceFields(c) : Reflect.fields(obj));
		}

		if (!specialFields.exists(name)) return false;
		if (Reflect.isFunction(UnsafeReflect.getProperty(obj, name))) return false;

		UnsafeReflect.setProperty(obj, name, v);
		return true;
	}

	function assign(e1:Expr, e2:Expr):Dynamic {
		var v = expr(e2);
		switch (Tools.expr(e1)) {
			case EIdent(id):
				var l = locals.get(id);
				if (l != null && l.isFinal)
					return error(ECustom('Cannot reassign final variable $id'));
				if (l == null) {
					syncRootLocal(id, v);
					var r = cachedAssignValue(id, v);
					if (r != _ASSIGN_FALLBACK) return r;
					return assignIdentSlow(id, v, false);
				} else if (l.r is Property) {
					var prop:Property = cast l.r;
					return prop.set(v, isBypassAccessor);
				} else {
					l.r = v;
					if (l.depth == 0)
						setVar(id, v);
				}
			case EField(e, f, s):
				var obj = expr(e);
				if(s && obj == null) return null;
				if(obj == null) accessNull(e, f);
				v = set(obj, f, v);
			case EArray(e, index):
				var arr:Dynamic = expr(e);
				if(arr == null) error(ECustom('Cannot use [], ${Printer.toString(e)} is null'));
				var index:Dynamic = expr(index);
				var r = tryArrayAccessSet(arr, index, v);
				if (r != null) return r;
				if (isMap(arr)) {
					setMapValue(getMap(arr), index, v);
				} else {
					arr[index] = v;
				}

			default:
				error(EInvalidOp("="));
		}
		return v;
	}

	function evalAssignOp(op:Binop, e1:Expr, e2:Expr):Dynamic {
		var v;
		var ncoal = op == OpNcoalAssign; // ??= should only evaluate the right side when the left is null
		switch Tools.expr(e1) {
			case EIdent(id):
				var l = locals.get(id);
				if (l != null && l.isFinal)
					return error(ECustom('Cannot reassign final variable $id'));
				if (l == null) {
					var cur:Dynamic = expr(e1);
					if(ncoal && cur != null) return cur;
					v = applyAssignOp(op, cur, expr(e2));
					syncRootLocal(id, v);
					var r = cachedAssignValue(id, v);
					if (r != _ASSIGN_FALLBACK) return r;
					return assignIdentSlow(id, v, true);
				}
				var cur:Dynamic = (l.r is Property) ? (cast l.r:Property).get(isBypassAccessor) : l.r;
				if(ncoal && cur != null) return cur;
				v = applyAssignOp(op, cur, expr(e2));
				if (l.r is Property) {
					var prop:Property = cast l.r;
					return prop.set(v, isBypassAccessor);
				}
				l.r = v;
				if (l.depth == 0)
					setVar(id, v);
			case EField(e, f, s):
				var obj = expr(e);
				if(s && obj == null) return null;
				if(obj == null) accessNull(e, f);
				var cur:Dynamic = get(obj, f);
				if(ncoal && cur != null) return cur;
				v = applyAssignOp(op, cur, expr(e2));
				v = set(obj, f, v);
			case EArray(e, index):
				var arr:Dynamic = expr(e);
				if(arr == null) error(ECustom('Cannot use [], ${Printer.toString(e)} is null'));
				var index:Dynamic = expr(index);
				var isAbstract = arr is IHScriptAbstractBehaviour && cast(arr, IHScriptAbstractBehaviour).hasArr;
				var map = !isAbstract && isMap(arr) ? getMap(arr) : null;
				var cur:Dynamic = isAbstract ? tryArrayAccessGet(arr, index) : map != null ? map.get(index) : arr[index];
				if(ncoal && cur != null) return cur;
				v = applyAssignOp(op, cur, expr(e2));
				if(isAbstract) tryArrayAccessSet(arr, index, v);
				else if(map != null) map.set(index, v);
				else arr[index] = v;
			default:
				return error(EInvalidOp(op.toString()));
		}
		return v;
	}

	static function applyAssignOp(op:Binop, v1:Dynamic, v2:Dynamic):Dynamic {
		switch (op) {
			case OpSubAssign | OpMultAssign | OpDivAssign | OpModAssign:
				var f1:Float = v1;
				var f2:Float = v2;
				return switch (op) {
					case OpSubAssign: f1 - f2;
					case OpMultAssign: f1 * f2;
					case OpDivAssign: f1 / f2;
					default: f1 % f2;
				};
			default:
				return switch (op) {
					case OpAddAssign: v1 + v2;
					case OpAndAssign: v1 & v2;
					case OpOrAssign: v1 | v2;
					case OpXorAssign: v1 ^ v2;
					case OpShlAssign: v1 << v2;
					case OpShrAssign: v1 >> v2;
					case OpUshrAssign: v1 >>> v2;
					case OpNcoalAssign: v1 == null ? v2 : v1;
					default: null;
				};
		}
	}

	static final _ASSIGN_FALLBACK:{} = {};

	function cachedAssignValue(id:String, v:Dynamic):Dynamic {
		if (!cacheValid) return _ASSIGN_FALLBACK;
		var loc = varLocationCache.get(id);
		if (loc == null) return _ASSIGN_FALLBACK;
		switch (loc) {
			case VGlobal:
				var cur = variables.get(id);
				if (cur is Property) return (cast cur:Property).set(v, isBypassAccessor);
				variables.set(id, v);
				return v;
			case VPublic:
				var cur = publicVariables.get(id);
				if (cur is Property) return (cast cur:Property).set(v, isBypassAccessor);
				publicVariables.set(id, v);
				return v;
			case VStatic:
				var cur = staticVariables.get(id);
				if (cur is Property) return (cast cur:Property).set(v, isBypassAccessor);
				staticVariables.set(id, v);
				return v;
			case VClassStatic: return __staticOwner.setField(id, v);
			case VScriptObject:
				if (_scriptObjectType == SObject || isBypassAccessor) {
					UnsafeReflect.setField(scriptObject, id, v);
					return v;
				}
				UnsafeReflect.setProperty(scriptObject, id, v);
				return UnsafeReflect.field(scriptObject, id);
			case VCustomClassBypass:
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				obj.__allowSetGet = false;
				var res = obj.hset(id, v);
				obj.__allowSetGet = true;
				return res;
			case VCustomClass:
				return (cast scriptObject:IHScriptCustomAccessBehaviour).hset(id, v);
			case VAccessBehaviourBypass:
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				obj.__allowSetGet = false;
				var res = obj.hset(id, v);
				obj.__allowSetGet = true;
				return res;
			case VAccessBehaviour:
				return (cast scriptObject:IHScriptCustomAccessBehaviour).hset(id, v);
			case VBehaviourClass:
				return (cast scriptObject:IHScriptCustomBehaviour).hset(id, v);
			case VScriptObjectGetter, VNotFound:
				return _ASSIGN_FALLBACK; // fall back to the slow path
		}
		return _ASSIGN_FALLBACK;
	}

	function assignIdentSlow(id:String, v:Dynamic, doException:Bool):Dynamic {
		if (__staticOwner != null && __staticOwner.hasField(id)) {
			varLocationCache.set(id, VClassStatic);
			return __staticOwner.setField(id, v);
		}

		if (hasScriptObject && !varExists(id)) {
			var instanceHasField = __instanceFields.exists(id);

			if (_scriptObjectType == SObject && instanceHasField) {
				UnsafeReflect.setField(scriptObject, id, v);
				return v;
			} else if((_scriptObjectType == SCustomClass && instanceHasField) || _scriptObjectType == SAccessBehaviourObject) {
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				if(isBypassAccessor) {
					obj.__allowSetGet = false;
					var res = obj.hset(id, v);
					obj.__allowSetGet = true;
					return res;
				}
				return obj.hset(id, v);
			}
			else if (_scriptObjectType == SBehaviourClass) {
				var obj:IHScriptCustomBehaviour = cast scriptObject;
				return obj.hset(id, v);
			}

			if (instanceHasField) {
				if(isBypassAccessor) {
					UnsafeReflect.setField(scriptObject, id, v);
					return v;
				} else {
					UnsafeReflect.setProperty(scriptObject, id, v);
					return UnsafeReflect.field(scriptObject, id);
				}
			} else if (__instanceFields.exists('set_$id')) { // setter
				return UnsafeReflect.getProperty(scriptObject, 'set_$id')(v);
			} else {
				varLocationCache.remove(id);
				setVar(id, v);
			}
		} else {
			var obj = resolve(id, doException, false);
			if (obj != null && obj is Property) {
				var prop:Property = cast obj;
				return prop.set(v, isBypassAccessor);
			}
			varLocationCache.remove(id);
			setVar(id, v);
		}
		return v;
	}

	function increment(e:Expr, prefix:Bool, delta:Int):Dynamic {
		#if hscriptPos
		curExpr = e;
		var e = e.e;
		#end
		switch (e) {
			case EIdent(id):
				var l = locals.get(id);
				if(l != null) {
					if(l.isFinal)
						return error(ECustom('Cannot increment final variable $id'));
					var v:Dynamic = l.r;
					var prop:Property = null;
					if (v is Property) {
						prop = cast v;
						v = prop.get(isBypassAccessor);
					}

					if (prefix) {
						v += delta;
						if (prop != null)
							prop.set(v, isBypassAccessor);
						else {
							l.r = v;
							if (l.depth == 0) setVar(id, v);
						}
					} else {
						if (prop != null)
							prop.set(v + delta, isBypassAccessor);
						else {
							final value:Dynamic = v + delta;
							l.r = value;
							if (l.depth == 0) setVar(id, value);
						}
					}
					return v;
				} else {
					var v:Dynamic = resolve(id, true, false);
					var prop:Property = null;
					if (v is Property) {
						prop = cast v;
						v = prop.get(isBypassAccessor);
					}

					// can't we just type this as an int?
					var next:Dynamic = v + delta;
					if(prop != null) {
						prop.set(next, isBypassAccessor);
					} else {
						syncRootLocal(id, next);
						if(!cachedSet(id, next)) {
							varLocationCache.remove(id);
							setVar(id, next);
						}
					}
					if(prefix) v = next;
					return v;
				}
			case EField(e, f, s):
				var obj = expr(e);
				if(s && obj == null) return null;
				if(obj == null) accessNull(e, f);
				var v:Dynamic = get(obj, f);
				if (prefix) {
					v += delta;
					set(obj, f, v);
				} else
					set(obj, f, v + delta);
				return v;
			case EArray(e, index):
				var arr:Dynamic = expr(e);
				if(arr == null) error(ECustom('Cannot use [], ${Printer.toString(e)} is null'));
				var index:Dynamic = expr(index);
				if (isMap(arr)) {
					var map = getMap(arr);

					var v = map.get(index);
					if (prefix) {
						v += delta;
						map.set(index, v);
					} else {
						map.set(index, v + delta);
					}
					return v;
				} else {
					var v = arr[index];
					if (prefix) {
						v += delta;
						arr[index] = v;
					} else
						arr[index] = v + delta;
					return v;
				}
			default:
				return error(EInvalidOp((delta > 0) ? "++" : "--"));
		}
	}

	public function execute(expr:Expr):Dynamic {
		depth = 0;
		flow = FNone;
		// The parser gives a script of one statement without a block around it
		blockDepth = Tools.expr(expr).match(EBlock(_)) ? 0 : 1;
		(locals ??= new Map()).clear();
		rootLocals.clear();
		(declared ??= []).resize(0);
		return exprReturn(expr);
	}

	public var printCallStack:Bool = false;

	/**
	 * Set for the next `expr` when it is a statement, what runs it then looks at `flow` afterwards.
	 * `return`, `break` and `continue` can just set that, inside of an expression they have to throw, which is slow.
	 * The idea is from hxScript (https://github.com/MeguminBOT/hxscript).
	**/
	var isStatement:Bool = false;
	var flow:Flow = FNone;

	inline function statement(e:Expr, isStatement:Bool = true):Dynamic {
		this.isStatement = isStatement;
		return expr(e);
	}

	function exprReturn(e):Dynamic {
		// Whatever leaves a block early skips the end of EBlock
		var oldBlockDepth:Int = blockDepth;
		try {
			var v:Dynamic = statement(e);
			if (flow == FNone)
				return v;
			var ended:Flow = flow;
			flow = FNone;
			switch (ended) {
				case FBreak:
					throw SBreak;
				case FContinue:
					throw SContinue;
				default:
					v = returnValue;
					returnValue = null;
					return v;
			}
		} catch (e:Stop) {
			blockDepth = oldBlockDepth;
			switch (e) {
				case SBreak:
					throw "Invalid break";
				case SContinue:
					throw "Invalid continue";
				case SReturn:
					var v = returnValue;
					returnValue = null;
					return v;
			}
		} catch (e:Error) {
			blockDepth = oldBlockDepth;
			if (errorHandler != null) {
				errorHandler(e);
			} else {
				throw e;
			}
			return null;
		} catch (e:Dynamic) {
			blockDepth = oldBlockDepth;
			var errStr = printCallStack ? Std.string(e) + "\n" + CallStack.toString(CallStack.exceptionStack(true)) : Std.string(e);
			if (errorHandler != null) {
				#if hscriptPos
				errorHandler(new Error(ECustom(errStr), curExpr.pmin, curExpr.pmax, curExpr.origin, curExpr.line));
				#else
				errorHandler(Error.ECustom(errStr));
				#end
			} else {
				throw e;
			}
			return null;
		}
		return null;
	}

	public function duplicate<T>(h:Map<String, T>) {
		var h2 = new Map();
		var keys = h.keys();
		var _hasNext = keys.hasNext;
		var _next = keys.next;
		while (_hasNext()) {
			var k = _next();
			h2.set(k, h.get(k));
		}
		return h2;
	}

	inline function restore(old:Int):Void {
		while (declared.length > old) {
			var d = declared.pop();
			locals.set(d.n, d.old);
		}
	}

	// A case on a name that is already a variable compares with it instead of capturing
	function isDefined(n:String):Bool {
		return resolve(n, false) != null;
	}

	/** In the arguments of an enum a name only compares if it's an enum value too, others are new variables. **/
	function matchPatternValue(p:Expr, v:Dynamic, inEnum:Bool = false):Bool {
		switch (Tools.expr(p)) {
			case EIdent("_"):
				return true;
			case EIdent(n):
				var known:Dynamic = resolve(n, false);
				if (inEnum ? (known is HEnumValue || Reflect.isEnumValue(known)) : known != null)
					return EnumValueTools.same(known, v);
				capture(n, v);
				return true;
			case EVar(n): // `case var n`
				capture(n, v);
				return true;
			case EConst(CInt(i)):
				return v == i;
			case EConst(CFloat(f)):
				return v == f;
			case EConst(CString(s)):
				return v == s;
			case EParent(p):
				return matchPatternValue(p, v, inEnum);
			case EArrayDecl(elements):
				return v is Array && matchArrayPattern(cast v, elements);
			case EObject(fields):
				return v != null && !(v is Array) && !(v is String) && !(v is Bool) && !(v is Float) && matchObjectPattern(v, fields);
			case ECall(e, params):
				return switch (Tools.expr(e)) {
					case EField(_, f) | EIdent(f): matchEnumPattern(v, f, params);
					default: false;
				}
			case EBinop(OpOr, p1, p2):
				var saved = declared.length;
				if (matchPatternValue(p1, v, inEnum))
					return true;
				restore(saved);
				return matchPatternValue(p2, v, inEnum);
			case EBinop(OpAssign, name, p):
				switch (Tools.expr(name)) {
					case EIdent(n) if (matchPatternValue(p, v, inEnum)):
						capture(n, v);
						return true;
					default:
						return false;
				}
			case EBinop(OpArrowFn, e, p): // `_.length => 3`
				capture("_", v);
				return matchPatternValue(p, expr(e));
			default:
				return EnumValueTools.same(expr(p), v);
		}
	}

	function capture(n:String, v:Dynamic):Void {
		declared.push({n: n, old: locals.get(n), depth: depth});
		locals.set(n, {r: v, depth: innerDepth(), isFinal: false});
	}

	function matchEnumPattern(v:Dynamic, name:String, params:Array<Expr>):Bool {
		if (!(v is HEnumValue) && !Reflect.isEnumValue(v) || EnumValueTools.getName(v) != name)
			return false;
		var args = EnumValueTools.getParameters(v);
		var saved = declared.length;
		for (i => p in params) {
			if (!matchPatternValue(p, args[i], true)) {
				restore(saved);
				return false;
			}
		}
		return true;
	}

	function matchArrayPattern(val:Array<Dynamic>, elements:Array<Expr>):Bool {
		if (val.length != elements.length) return false;
		var saved = declared.length;
		for (i in 0...elements.length) {
			if (!matchPatternValue(elements[i], val[i])) {
				restore(saved);
				return false;
			}
		}
		return true;
	}

	function matchObjectPattern(val:Dynamic, fields:Array<ObjectField>):Bool {
		var saved = declared.length;
		for (f in fields) {
			var fieldVal = Reflect.field(val, f.name);
			if (!matchPatternValue(f.e, fieldVal)) {
				restore(saved);
				return false;
			}
		}
		return true;
	}

	public static function getMetas(val:Dynamic):Array<Dynamic> {
		return UnsafeReflect.field(val, "__metas");
	}

	public static function getMeta(val:Dynamic, name:String):Dynamic {
		var metas = getMetas(val);
		if(metas == null) return null;
		for(m in metas)
			if(m.name == name) return m.params;
		return null;
	}

	public static function hasMeta(val:Dynamic, name:String):Bool {
		return getMeta(val, name) != null;
	}

	function tryOpOverload(op:String, a:Dynamic, ?b:Dynamic):Null<Dynamic> {
		if (a is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast a;
			if (ab.hasOp) return ab.hop(op, a, b);
		}
		// Also check right operand for symmetry
		if (b != null && b is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast b;
			if (ab.hasOp) return ab.hop(op, a, b);
		}
		return null;
	}

	function tryArrayAccessGet(obj:Dynamic, key:Dynamic):Null<Dynamic> {
		if (obj is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast obj;
			if (ab.hasArr) return ab.harrayget(key);
		}
		return null;
	}

	function tryArrayAccessSet(obj:Dynamic, key:Dynamic, val:Dynamic):Null<Dynamic> {
		if (obj is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast obj;
			if (ab.hasArr) return ab.harrayset(key, val);
		}
		return null;
	}

	function tryResolve(obj:Dynamic, name:String):Null<Dynamic> {
		if (obj is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast obj;
			if (ab.hasResolve) return ab.hresolve(name);
		}
		// also check for __resolve method
		try {
			var resolveFn = UnsafeReflect.field(obj, "__resolve");
			if (resolveFn != null && Reflect.isFunction(resolveFn)) {
				return resolveFn(name);
			}
		} catch(e:Dynamic) {}
		return null;
	}

	// @:from / @:to: applies stored conversion functions
	// For @:to: if val has a @:to conversion registered (instance method on a custom class,
	// or static method on a custom class via "using"), call it. Optionally restrict to a target type name.
	public static function tryConvertTo(val:Dynamic, ?targetType:String):Dynamic {
		if (val == null) return null;
		var list:Array<Dynamic> = UnsafeReflect.field(val, "__conversions_to");
		if (list == null) return null;
		for (entry in list) {
			if (targetType != null && entry.targetType != targetType) continue;
			try {
				if (Reflect.hasField(entry, "fn") && entry.fn != null && Reflect.isFunction(entry.fn)) {
					return entry.fn();
				} else if (Reflect.hasField(entry, "fieldName") && val is IHScriptCustomClassBehaviour) {
					var beh:IHScriptCustomClassBehaviour = cast val;
					var bound = beh.hget(entry.fieldName);
					if (bound != null && Reflect.isFunction(bound)) return Reflect.callMethod(val, bound, []);
				}
			} catch(e:Dynamic) {}
		}
		return null;
	}

	// For @:from: try to create an instance of targetType (a CustomClassHandler) from val,
	// using any static @:from function registered on it.
	public static function tryConvertFrom(targetType:Dynamic, val:Dynamic):Dynamic {
		if (targetType == null) return null;
		var list:Array<Dynamic> = UnsafeReflect.field(targetType, "__conversions_from");
		if (list == null) return null;
		for (entry in list) {
			try {
				var fn:Dynamic = entry.fn;
				if (fn != null && Reflect.isFunction(fn)) {
					var result = Reflect.callMethod(null, fn, [val]);
					if (result != null) return result;
				}
			} catch(e:Dynamic) {}
		}
		return null;
	}

	function tryCallable(obj:Dynamic, args:Array<Dynamic>):Null<Dynamic> {
		if (obj is IHScriptAbstractBehaviour) {
			var ab:IHScriptAbstractBehaviour = cast obj;
			if (ab.hasCall) return ab.hcall(args);
		}
		// also check for __call method
		try {
			var callFn = UnsafeReflect.field(obj, "__call");
			if (callFn != null && Reflect.isFunction(callFn)) {
				return UnsafeReflect.callMethodSafe(obj, callFn, args);
			}
		} catch(e:Dynamic) {}
		return null;
	}

	public inline function error(e:#if hscriptPos ErrorDef #else Error #end, rethrow = false):Dynamic {
		#if hscriptPos var e = makeError(e); #end

		if(!rethrow) 
			throw e;
		else
			this.rethrow(e);
		
		return null;
	}

	public inline function warn(e:#if hscriptPos ErrorDef #else Error #end) {
		#if hscriptPos var e = makeError(e); #end
		
		if(warnHandler != null)
			warnHandler(e);
		else
			trace('[ Warning ] ${Printer.errorToString(e)}');
	}

	#if hscriptPos
	function makeError(e:ErrorDef, ?hint:Void->Null<String>):Error {
		var error = new Error(e, curExpr.pmin, curExpr.pmax, curExpr.origin, curExpr.line, source);
		error.hint = hint;
		return error;
	}
	#end

	/** Everything there is to know about something that went wrong in this script, with the line of it. **/
	public function describe(e:Dynamic):String {
		#if hscriptPos
		if (e is Error)
			return (cast e:Error).describe();
		#else
		if (e is Error)
			return Printer.errorToString(e);
		#end
		var text = e is Exception ? (cast e:Exception).message : Std.string(e);
		if (~/^Null (Object Reference|Access|Function Pointer)/.match(text))
			text = 'Something in this line is null ($text)';
		#if hscriptPos
		if (curExpr != null)
			return makeError(ECustom(text)).describe(false);
		#end
		return text;
	}

	function unknownVariable(id:String):Void {
		#if hscriptPos
		var name = id.split(".")[0];
		var names = [for (n => l in locals) if (l != null) n];
		throw makeError(EUnknownVariable(id), () -> ErrorTools.findImport(name) ?? ErrorTools.didYouMean(name, names.concat(getNames())));
		#else
		error(EUnknownVariable(id));
		#end
	}

	/** Every name the script can use, other than the variables of a function. **/
	function getNames():Array<String> {
		var names = ErrorTools.fieldsOf(specialObject.obj).concat(ErrorTools.fieldsOf(__staticOwner));
		for (map in ([variables, publicVariables, staticVariables, customClasses, __instanceFields]:Array<Map<String, Dynamic>>))
			if (map != null)
				for (name in map.keys()) names.push(name);
		return names;
	}

	inline function rethrow(e:Dynamic):Void {
		#if hl
		hl.Api.rethrow(e);
		#elseif neko
		neko.Lib.rethrow(e);
		#else
		throw e;
		#end
	}

	inline function getProperty(o:Null<Dynamic>, n:String, allowProperty:Bool = true):Dynamic {
		if(allowProperty && o != null && o is Property) 
			return (cast o:Property).get(isBypassAccessor);
		else
			return o;
	}

	public function resolve(id:String, doException:Bool = true, allowProperty:Bool = true):Dynamic {
		if (id == null)
			return null;
		// StringTools.trim is O(1) on the leading/trailing whitespace and returns the original
		// reference when there is none, so it must NOT be pre-guarded by full-string scans.
		id = StringTools.trim(id);

		if(inCustomClass && id == 'super') {
			var customClass:IHScriptCustomClassBehaviour = cast scriptObject;
			var superClass = customClass.hget('superClass');
			return superClass == null ? customClass.hget('superConstructor') : superClass;
		}

		var l = locals.get(id);
		if(l != null) {
			return getProperty(l.r, id, allowProperty);
		}

		if(cacheValid) {
			var loc = varLocationCache.get(id);
			if(loc != null) {
				return switch(loc) {
					case VGlobal: getProperty(variables.get(id), id, allowProperty);
					case VPublic: getProperty(publicVariables.get(id), id, allowProperty);
					case VStatic: getProperty(staticVariables.get(id), id, allowProperty);
					case VScriptObject: isBypassAccessor ? UnsafeReflect.field(scriptObject, id) : UnsafeReflect.getProperty(scriptObject, id);
					case VScriptObjectGetter: UnsafeReflect.getProperty(scriptObject, 'get_$id')();
					case VClassStatic: __staticOwner.getField(id, allowProperty);
					case VCustomClass: (cast scriptObject:IHScriptCustomAccessBehaviour).hget(id);
					case VCustomClassBypass:
						var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
						obj.__allowSetGet = false;
						var res = obj.hget(id);
						obj.__allowSetGet = true;
						res;
					case VBehaviourClass: (cast scriptObject:IHScriptCustomBehaviour).hget(id);
					case VAccessBehaviour: (cast scriptObject:IHScriptCustomAccessBehaviour).hget(id);
					case VAccessBehaviourBypass:
						var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
						obj.__allowSetGet = false;
						var res = obj.hget(id);
						obj.__allowSetGet = true;
						res;
					case VNotFound:
						var type = resolveType(id);
						if (type == null && doException) unknownVariable(id);
						type;
				}
			}
		}

		var v = variables.get(id);
		if (v != null) {
			varLocationCache.set(id, VGlobal);
			return getProperty(v, id, allowProperty);
		}
		if (variables.exists(id)) { // exists, but holds a null value
			varLocationCache.set(id, VGlobal);
			return null;
		}
		v = publicVariables.get(id);
		if (v != null) {
			varLocationCache.set(id, VPublic);
			return getProperty(v, id, allowProperty);
		}
		if (publicVariables.exists(id)) {
			varLocationCache.set(id, VPublic);
			return null;
		}
		v = staticVariables.get(id);
		if (v != null) {
			varLocationCache.set(id, VStatic);
			return getProperty(v, id, allowProperty);
		}
		if (staticVariables.exists(id)) {
			varLocationCache.set(id, VStatic);
			return null;
		}

		var cc = customClasses.get(id);
		if (cc != null)
			return cc;

		if (specialObject != null && specialObject.obj != null) {
			var specialObj = specialObject.obj;
			var exclusions = specialObject.exclusions;
			
			if (exclusions == null || !exclusions.contains(id)) {
				try {
					var val = UnsafeReflect.getProperty(specialObj, id);
					if (specialObject.includeFunctions == false && Reflect.isFunction(val)) {
						// Skip functions if includeFunctions is false
					} else {
						return val;
					}
				} catch (e:Dynamic) {
					// Property not accessible, continue to next check
				}
			}
		}

		if (hasScriptObject) {
			// search in object
			if (id == "this") {
				return scriptObject;
			}
			var instanceHasField = __instanceFields.exists(id);

			if (_scriptObjectType == SObject && instanceHasField) {
				varLocationCache.set(id, VScriptObject);
				return UnsafeReflect.field(scriptObject, id);
			} else if((_scriptObjectType == SCustomClass && instanceHasField) || _scriptObjectType == SAccessBehaviourObject) {
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				if(isBypassAccessor) {
					varLocationCache.set(id, VCustomClassBypass);
					obj.__allowSetGet = false;
					var res = obj.hget(id);
					obj.__allowSetGet = true;
					return res;
				}
				varLocationCache.set(id, VCustomClass);
				return obj.hget(id);
			} else if(_scriptObjectType == SBehaviourClass) {
				varLocationCache.set(id, VBehaviourClass);
				var obj:IHScriptCustomBehaviour = cast scriptObject;
				return obj.hget(id);
			}

			if (instanceHasField) {
				if(isBypassAccessor) {
					varLocationCache.set(id, VScriptObject);
					return UnsafeReflect.field(scriptObject, id);
				} else {
					varLocationCache.set(id, VScriptObject);
					return UnsafeReflect.getProperty(scriptObject, id);
				}
			} else if (__instanceFields.exists('get_$id')) { // getter
				return UnsafeReflect.getProperty(scriptObject, 'get_$id')();
			}
		}
		
		// @:resolve fallback
		if (hasScriptObject) {
			var r = tryResolve(scriptObject, id);
			if (r != null) return r;
		}

		if (__staticOwner != null && __staticOwner.hasField(id)) {
			varLocationCache.set(id, VClassStatic);
			return __staticOwner.getField(id, allowProperty);
		}

		varLocationCache.set(id, VNotFound);
		var type = resolveType(id);
		if (type == null && doException)
			unknownVariable(id);
		return type;
	}

	function resolveType(id:String):Dynamic {
		var type:Dynamic = __typeResolveCache.get(id);
		if (type == null && !isBlocked(id)) {
			type = Tools.safeResolveClass(id);
			if (type == null)
				type = Tools.safeResolveEnum(id);
			if (type != null)
				__typeResolveCache.set(id, type);
		}
		return type ?? abstractValues.get(id);
	}

	public function invalidateCache():Void {
		varLocationCache.clear();
		__typeResolveCache.clear();
		cacheValid = true;
	}

	public static var importRedirects:Map<String, String> = new Map();
	public static function getImportRedirect(className:String):String {
		if(importRedirects == null) return className;
		return importRedirects.get(className) ?? className;
	}

	// Made by `TypedefHandler`. A typedef is an empty string if it's a structure or a function
	static final typedefs:Map<String, String> = [for(sides in readResource("hscript_typedefs")) sides[0] => sides[1]];
	static final constants:Map<String, String> = [for(sides in readResource("hscript_constants")) sides[0] => sides[1]];
	static final abstracts:Map<String, Array<Class<Dynamic>>> = {
		final map:Map<String, Array<Class<Dynamic>>> = [];
		for(sides in readResource("hscript_abstracts")) {
			final shadow = Type.resolveClass(sides[1] + "_HSC");
			if(shadow == null) continue;
			if(!map.exists(sides[0])) map.set(sides[0], []);
			map.get(sides[0]).push(shadow);
		}
		map;
	}

	static function readResource(name:String):Array<Array<String>> {
		final text = haxe.Resource.getString(name);
		return text == null || text == "" ? [] : [for(line in text.split("\n")) {
			final i = line.indexOf("=");
			[line.substr(0, i), line.substr(i + 1)];
		}];
	}

	/** Finds the `static inline` variables of a class, and what the abstract of an object adds to it. **/
	public static function getHidden(o:Dynamic, f:String):Dynamic {
		if(o is Class) {
			final value = constants.get(Type.getClassName(o) + "." + f);
			return value == null ? null : haxe.Unserializer.run(value);
		}
		// A script can throw any value, `e.message` is for the ones of haxe.Exception
		if(f == "message" && (o is String || o is Error))
			return Std.string(o);
		if(o is HEnumValue || Reflect.isEnumValue(o)) {
			final method = UnsafeReflect.field(EnumValueTools, f);
			return method == null ? null : Reflect.makeVarArgs(args -> Reflect.callMethod(null, method, [o].concat(args)));
		}
		final cls = Type.getClass(o);
		final shadows = cls == null ? null : abstracts.get(Type.getClassName(cls));
		if(shadows != null) for(shadow in shadows) {
			final getter = Reflect.field(shadow, "hget_" + f);
			if(getter != null) return getter(o);
			final method = Reflect.field(shadow, "hcall_" + f);
			if(method != null) return Reflect.makeVarArgs(args -> method(o, args));
		}
		return null;
	}

	/** The type a typedef is, any other name stays the same. **/
	public static function getTypedef(name:String):String {
		return typedefs.get(name) ?? name;
	}

	public var localImportRedirects:Map<String, String>;
	public function getLocalImportRedirect(className:String):String {
		className = getImportRedirect(className);
		if (localImportRedirects != null)
			className = localImportRedirects.get(className) ?? className;
		return className;
	}

	/** Handles `class Foo { ... }` declarations (extracted from the expr() switch). **/
	@:noInline
	function exprClass(name:String, fields:Array<Expr>, extend:String, interfaces:Array<String>, isFinal:Bool):Void {
		// TODO: module isolation
		var oldName:String = name;
		var hasAlias:Bool = (setAlias != null && beforeAlias == oldName);
		var toSetName:String = hasAlias ? setAlias : oldName;

		if (customClasses.get(toSetName) != null) {
			warn(EAlreadyExistingClass(toSetName));
			return; // ignore it
		}

		inline function importVar(thing:String):String {
			if (thing == null)
				return null;
			final variable:Dynamic = variables.get(thing);
			return variable is Class ? Type.getClassName(variable) : thing;
		}
		var cls:CustomClassHandler = new CustomClassHandler(this, oldName, fields, importVar(extend), [for (i in interfaces) importVar(i)], isFinal);
		customClasses.set(toSetName, cls);
		varLocationCache.remove(toSetName); // a previously-cached VNotFound must not shadow the newly registered class
		__typeResolveCache.remove(toSetName);
		if(hasAlias) {
			customClasses.set(oldName, cls); // Allow usage in the same module
			varLocationCache.remove(oldName);
			__typeResolveCache.remove(oldName);
			beforeAlias = null;
			setAlias = null;
		}
	}

	/** Handles `import` / `using` statements (extracted from the expr() switch). **/
	@:noInline
	@:access(hscript.CustomClassHandler)
	function exprImport(clsName:String, aliasAs:Null<String>, isUsing:Bool, isStar:Bool):Void {
		if(!importEnabled) return;
		
		if(isStar) {
			var realClassName = clsName;
			if(isBlocked(realClassName)) return;

			var cls = Type.resolveClass(realClassName);
			if(cls == null) {
				// not a class, so a package
				#if !hscriptNoWildcardImports
				if(!allowWildcardImports) {
					error(ECustom('Wildcard imports are disabled'));
				}
				exprImportWildcard(clsName.trim());
				#else
				error(ECustom('Wildcard imports are omitted from this build'));
				#end
				return;
			}
			if(cls != null) {
				for(field in Reflect.fields(cls)) {
					if(!variables.exists(field)) {
						var t:Dynamic = Reflect.field(cls, field);
						if(t != null && (Type.getClass(t) != null || Type.getEnum(t) != null)) {
							variables.set(field, t);
						}
					}
				}
				var statics = Type.getClassFields(cls);
				for(f in statics) {
					if(!variables.exists(f)) {
						var t:Dynamic = Reflect.getProperty(cls, f);
						if(t != null && (Type.getClass(t) != null || Type.getEnum(t) != null)) {
							variables.set(f, t);
						}
					}
				}
			}
			return;
		}

		var splitClassName:Array<String> = [for (e in clsName.split(".")) e.trim()];
		var realClassName = splitClassName.join(".");
		var claVarName = splitClassName[splitClassName.length - 1];
		var toSetName = aliasAs != null ? aliasAs : claVarName;
		var oldClassName = realClassName;
		var oldSplitName = splitClassName.copy();

		if(variables.exists(toSetName)) { // class is already imported 
			if(isUsing && !usingHandler.entryExists(toSetName))
				setUsing(toSetName, variables.get(toSetName)); 

			return;
		}

		if(customClasses.get(toSetName) != null) { // custom class is already parsed and imported 
			// NOTE: you will need to create/import 
			// the custom class first before
			// setting the extension
			if(isUsing && !usingHandler.entryExists(toSetName))
				setCustomClassUsing(toSetName, customClasses.get(toSetName));

			return;
		}
		
		// TODO: extract this method
		function importResolve(__clsName:String):Null<Dynamic> {
			var _realClassName = getLocalImportRedirect(__clsName);
			_realClassName = getTypedef(_realClassName);
			if(isBlocked(_realClassName)) {
				warn(ECustom('Invalid class: $_realClassName is blacklisted'));
				return null;
			}

			var _cl = Tools.safeResolveClass(_realClassName);
			if(_cl == null) _cl = Tools.safeResolveClass('${_realClassName}_HSC');
			return _cl;
		}

		var cl = importResolve(realClassName);
		var en = isBlocked(realClassName) ? null : Tools.safeResolveEnum(getTypedef(realClassName));
		//trace(realClassName, cl, en, splitClassName);

		// Allow for flixel.ui.FlxBar.FlxBarFillDirection;
		if(cl == null && en == null) {
			if(splitClassName.length > 1) {
				splitClassName.splice(-2, 1); // Remove the last last item
				realClassName = splitClassName.join(".");

				cl = importResolve(realClassName);
				en = isBlocked(realClassName) ? null : Tools.safeResolveEnum(getTypedef(realClassName));
			}
		}

		if(cl == null && en == null && typedefs.get(typedefs.exists(oldClassName) ? oldClassName : realClassName) == "") return;

		if(cl == null && en == null) {
			if(allowStaticImports && oldSplitName.length > 1) { //allows for static imports like "haxe.io.Path.normalize" for both compiled and scripted classes
				var clPth:Array<String> = oldSplitName.copy();
				var funcName:String = clPth.pop();
				var statField:Dynamic = null;

				// scripted class
				final handler = customClasses.get(clPth[clPth.length-1]);
				if(handler != null) {
					statField = handler.hasField(funcName) ? handler.getField(funcName, false) : null;
				} else {
					final parent = importResolve(clPth.join("."));
					if (parent != null) {
						statField = Reflect.getProperty(parent, funcName);
					} 
				}

				if(statField != null) {
					final varName = (toSetName != null && toSetName.length > 0 ? toSetName : funcName);
					variables.set(varName, statField);

					// clear cache
					varLocationCache.remove(varName);
					__typeResolveCache.remove(varName);
					
					return;
				}
			}

			beforeAlias = claVarName;
			setAlias = aliasAs;
			if(importFailedCallback == null || !importFailedCallback(oldSplitName, toSetName, isStar)){
				beforeAlias = null;
				setAlias = null;
				error(EInvalidClass(oldClassName));
			}
		} else {
			//If the first letter of the alias is not an uppercase letter, then throw an error.
			//We don't need to worry about this for static imports.
			if(toSetName != claVarName && !Tools.isUppercase(toSetName)) {
				error(ECustom("Type aliases must start with an uppercase letter"));
				return;
			}

			if(en != null) { // ENUM!!!!
				if(isUsing) {
					error(EInvalidClass(oldClassName));
					return;
				}

				var enumThingy:HEnum = {};
				for(c in en.getConstructors()) {
					try {
						//UnsafeReflect.setField(enumThingy, c, en.createByName(c));
						enumThingy.setEnum(c, en.createByName(c));
					} catch(e) {
						try {
							//UnsafeReflect.setField(enumThingy, c, UnsafeReflect.field(en, c));
							enumThingy.setEnum(c, UnsafeReflect.field(en, c));
						} catch(ex) {
							throw e;
						}
					}
				}
				variables.set(toSetName, enumThingy);
			} else { //Standard class
				if(isUsing) setUsing(toSetName, cl);
				variables.set(toSetName, cl);
			}
		}
	}

	#if !hscriptNoWildcardImports
	/** Handles `*`(wildcard) imports **/
	@:noInline // whatever this does
	function exprImportWildcard(pkg):Void {
		final types  = TypeListRegistry.get(pkg);
		
		if(types == null) {
			if (importFailedCallback == null || !importFailedCallback(pkg.split("."), null, true)) {
				// copying the invalid class error
				error(ECustom('Invalid package: $pkg was not found'));
			}
			return;
		}

		for (type in types) {
			final full = pkg + '.'+ type;

			if(isBlocked(full)) continue;
			if(variables.exists(type) || customClasses.exists(type)) continue;
			try exprImport(full, null, false, false) catch(e) {}
		}
	}
	#end

	/** Handles `enum` declarations (extracted from the expr() switch). **/
	@:noInline
	function exprEnum(en:EnumDecl, isAbstract:Bool):Void {
		if(isAbstract) {
			var enumObj:Dynamic = {};
			var enumType:String = 'Int';
			if(en.underlyingType != null) {
				enumType = switch(en.underlyingType) {
					case CTPath(path, _):
						path.join(".");
					default:
						''; // ???
				}
			}
			var enumName = en.name;
			var enumFields = en.fields;
			// Incremental implicit int value carried from the previous field:
			/*
			enum abstract Numeric(Int) {
				var Zero; // implicit value: 0
				var Ten = 10;
				var Eleven; // implicit value: 11
			}
			*/
			var lastValue:Dynamic = null;
			for (i => ef in enumFields) {
				var fieldName = ef.name;
				var fieldValue:Dynamic;
				if(ef.value != null) {
					fieldValue = expr(ef.value);
					if(enumType == 'Int' && Std.isOfType(fieldValue, Int))
						lastValue = fieldValue;
				} else {
					fieldValue = switch(enumType) {
						case 'Int':
							lastValue = lastValue != null ? Std.int(lastValue) + 1 : 0;
							lastValue;
						case 'String': fieldName;
						default: null;
					}
				}
				UnsafeReflect.setField(enumObj, fieldName, fieldValue);
				abstractValues.set(fieldName, fieldValue);
			}
			if(en.functions != null) {
				for(fn in en.functions) expr(fn);
			}
			variables.set(enumName, enumObj);
		} else {
			var enumThingy:HEnum = {};
			var enumName = en.name;
			var enumFields = en.fields;
			for (i => ef in enumFields) {
				var fieldName = ef.name;
				
				if(ef.args.length < 1) {
					var enumValue:HEnumValue = {
						enumName: enumName,
						fieldName: fieldName,
						index: i,
						args: []
					}

					enumThingy.setEnum(fieldName, enumValue);
				}
				else {
					var params = ef.args;
					var hasOpt = false, minParams = 0;
					for (p in params) {
						if (p.opt)
							hasOpt = true;
						else
							minParams++;
					}
						
					var f = function(args:Array<Dynamic>):HEnumValue {
						if (((args == null) ? 0 : args.length) != params.length) {
							if (args.length < minParams) {
								error(ECustom('$enumName.$fieldName needs ${minParams == 1 ? "1 argument" : '$minParams arguments'}, it got ${args.length}'));
							}
							var args2 = [];
							var extraParams = args.length - minParams;
							var pos = 0;
							for (p in params)
								if (p.opt) {
									if (extraParams > 0) {
										args2.push(args[pos++]);
										extraParams--;
									} else
										args2.push(null);
								} else
									args2.push(args[pos++]);
							args = args2;
						}
						return {
							enumName: enumName,
							fieldName: fieldName,
							index: i,
							args: args
						};
					};
					var f = Reflect.makeVarArgs(f);

					enumThingy.setEnum(fieldName, f);
				}
			}

			variables.set(en.name, enumThingy);
			for (ef in enumFields)
				if (!variables.exists(ef.name)) variables.set(ef.name, enumThingy.getEnum(ef.name));
		}
	}

	// TODO: separate large declarations (EClass, EEnum, etc...) into inline functions
	#if !debug
	@:noDebug // Greatly reduce the size of stack frames at the expense of worse debugging for this function (if used on non-debug builds).
	#end
	public function expr(e:Expr):Dynamic {
		#if hscriptPos
		curExpr = e;
		var e = e.e;
		#end
		final isStatement:Bool = this.isStatement;
		this.isStatement = false;
		switch (e) {
			case EPackage(_):
			case EClass(name, fields, extend, interfaces, isFinal):
				exprClass(name, fields, extend, interfaces, isFinal);
			case EImport(clsName, aliasAs, isUsing, isStar):
				exprImport(clsName, aliasAs, isUsing, isStar);
			case EEnum(en, isAbstract):
				exprEnum(en, isAbstract);
			case EInterface(name, fields, extend):
				variables.set(name, new HInterface(name, extend == null ? [] : [for (n in extend) variables.get(n)]));
				return null;

			case ETypedef(name, t):
				switch(t) {
					case CTPath(path, _):
						var fullPath = path.join(".");
						var cl = Type.resolveClass(fullPath);
						if(cl != null) {
							variables.set(name, cl);
						} else {
							var en = Type.resolveEnum(fullPath);
							if(en != null) {
								var enumThingy:HEnum = {};
								for(c in en.getConstructors()) {
									try {
										enumThingy.setEnum(c, en.createByName(c));
									} catch(e) {
										try {
											enumThingy.setEnum(c, UnsafeReflect.field(en, c));
										} catch(ex) {
											throw e;
										}
									}
								}
								variables.set(name, enumThingy);
							}
						}
					default:
				}
				return null;
			case EAbstract(name, underlyingType, fields):
				var methods:Map<String, Dynamic> = new Map();
				var ctor:Dynamic = null;
				for(f in fields) {
					var fe = Tools.expr(f);
					switch(fe) {
						case EFunction(_, _, fname, _):
							var fnObj = expr(f);
							if(fname == "new") ctor = fnObj;
							else methods.set(fname, fnObj);
						default:
							expr(f);
					}
				}
				var absObj = {
					hnew: function(args:Array<Dynamic>):Dynamic {
						var instance:Dynamic = {};
						for(k in methods.keys())
							UnsafeReflect.setField(instance, k, methods.get(k));
						UnsafeReflect.setField(instance, "__value__", args.length > 0 ? args[0] : null);
						if(ctor != null) Reflect.callMethod(null, ctor, args);
						return instance;
					}
				};
				if(depth == 0) variables.set(name, absObj);
				else locals.set(name, {r: absObj, depth: depth, isFinal: false});
				return null;
			case ERegex(e, f):
				return new EReg(e, f);
			case EConst(c):
				return switch (c) {
					case CInt(v): v;
					case CFloat(f): f;
					case CString(s): s;
					case CBool(b): b;
					case CNull: null;
				}
			case EIdent(id):
				return resolve(id);
			case EVar(n, t, init, isPublic, isStatic, _, isFinal, _, getter, setter, isVar):
				var hasGetSet:Bool = (getter != null || setter != null);
				if(depth > 0 && hasGetSet) {
					error(ECustom("Property Accessor for local variables is not allowed"));
					return null;
				}
				declared.push({
					n: n, 
					old: locals.get(n), 
					depth: depth
				});
				var isRoot:Bool = depth == 0 && blockDepth <= 1;
				if (isStatic && !isRoot) {
					var kept = staticLocals.get(e);
					if (kept == null) {
						kept = {r: init == null ? null : expr(init), depth: innerDepth(), isFinal: isFinal == true};
						staticLocals.set(e, kept);
					}
					locals.set(n, kept);
					return null;
				}
				var v:Dynamic = (init == null) ? (isClassBody && depth == 0 ? defaultOf(t) : null) : expr(init);
				var r:Dynamic = null;
				if (hasGetSet) 
					r = new Property(n, v, getter, setter, isVar, isStatic, this);
				else
					r = v;
				var declVar:DeclaredVar = {
					r: r,
					depth: isRoot ? 0 : innerDepth(),
					isFinal: isFinal == true
				};
				locals.set(n, declVar);
				if (isRoot) {
					varLocationCache.remove(n);
					if(allowStaticVariables && isStatic == true) {
						if(!staticVariables.exists(n))
							staticVariables.set(n, locals[n].r);
						// live only in the shared map, so functions don't capture a stale
						// local copy and miss cross-script writes
						locals.remove(n);
					} else if(allowPublicVariables && isPublic == true) {
						if(!publicVariables.exists(n))
							publicVariables.set(n, locals[n].r);
						locals.remove(n);
					} else {
						variables.set(n, locals[n].r);
						rootLocals.set(n, declVar);
					}
				}
				return null;
			case EParent(e):
				return expr(e);
			case EBlock(exprs):
				var old:Int = declared.length;
				blockDepth++;
				var v:Null<Dynamic> = null;
				for (e in exprs) {
					v = statement(e, isStatement);
					if (flow != FNone)
						break;
				}
				blockDepth--;
				restore(old);
				return v;
			case EField(e, f, s):
				/* the EField node itself; curExpr moves on while expr(e) runs */
				final fieldNode = #if hscriptPos curExpr #else null #end;
				var field:Null<Dynamic>;
				try {
					field = expr(e);
				} catch(exc:Dynamic) {
					var info = getFieldPathInfo(e, f, fieldNode);
					if(info != null) {
						var cl = resolveFieldTypeCached(info.fullPath);
						if(cl != null) return cl;
						if(s) return null;
						// With the first one known it is about what came after
						final root = info.path.split(".")[0];
						if(!isDefined(root) && resolve(root, false) == null) unknownVariable(info.path);
					}
					throw exc;
				}
				if(field == null) {
					var info = getFieldPathInfo(e, f, fieldNode);
					if(info != null) {
						var cl = resolveFieldTypeCached(info.fullPath);
						if(cl != null) return cl;
					}
					if(s) return null;
					accessNull(e, f);
				}
				return get(field, f);
			case EBinop(op, e1, e2):
				var opStr = op.toString();
				return switch(op) {
					case OpAdd, OpSub, OpMult, OpDiv, OpMod, OpAnd, OpOr, OpXor, OpShl, OpShr, OpUshr,
						 OpEq, OpNeq, OpGte, OpLte, OpGt, OpLt, OpInterval:
						var a:Dynamic = expr(e1);
						var b:Dynamic = expr(e2);
						var r = tryOpOverload(opStr, a, b);
						if (r != null) r
						else switch(op) {
							case OpAdd: (a is String || b is String) ? (Std.string(a) + Std.string(b)) : a + b;
							case OpSub: a - b;
							case OpMult: a * b;
							case OpDiv: a / b;
							case OpMod: a % b;
							case OpAnd: a & b;
							case OpOr: a | b;
							case OpXor: a ^ b;
							case OpShl: a << b;
							case OpShr: a >> b;
							case OpUshr: a >>> b;
							case OpEq: a == b;
							case OpNeq: a != b;
							case OpGte: a >= b;
							case OpLte: a <= b;
							case OpGt: a > b;
							case OpLt: a < b;
							case OpInterval: new IntIterator(a, b);
							default: error(EInvalidOp(opStr));
						}
					case OpBoolOr: expr(e1) == true || expr(e2) == true;
					case OpBoolAnd: expr(e1) == true && expr(e2) == true;
					case OpIs: checkIsType(e1, e2);
					case OpAssign: assign(e1, e2);
					case OpNcoal:
						var expr1:Dynamic = expr(e1);
						expr1 == null ? expr(e2) : expr1;
					case OpArrow: null;
					case OpAddAssign: evalAssignOp(OpAddAssign, e1, e2);
					case OpSubAssign: evalAssignOp(OpSubAssign, e1, e2);
					case OpMultAssign: evalAssignOp(OpMultAssign, e1, e2);
					case OpDivAssign: evalAssignOp(OpDivAssign, e1, e2);
					case OpModAssign: evalAssignOp(OpModAssign, e1, e2);
					case OpAndAssign: evalAssignOp(OpAndAssign, e1, e2);
					case OpOrAssign: evalAssignOp(OpOrAssign, e1, e2);
					case OpXorAssign: evalAssignOp(OpXorAssign, e1, e2);
					case OpShlAssign: evalAssignOp(OpShlAssign, e1, e2);
					case OpShrAssign: evalAssignOp(OpShrAssign, e1, e2);
					case OpUshrAssign: evalAssignOp(OpUshrAssign, e1, e2);
					case OpNcoalAssign: evalAssignOp(OpNcoalAssign, e1, e2);
					default: error(EInvalidOp(opStr));
				}
			case EUnop(op, prefix, e):
				var opStr = (prefix ? "" : "Post") + op.toString();
				var val:Dynamic = expr(e);
				var r = tryOpOverload(opStr, val);
				if (r != null) return r;
				switch (op) {
					case OpNot: return (val != true : Dynamic);
					case OpNeg: return -val;
					case OpIncrement: return increment(e, prefix, 1);
					case OpDecrement: return increment(e, prefix, -1);
					case OpNegBits: return ~val;
					default: error(EInvalidOp(opStr));
				}
			case ECall(e, params):
				inline function __getArgs() return (params.length > 0) ? makeArgs(params) : _EMPTY_ARGS;

				switch (Tools.expr(e)) {
					case EField(e, f, s):
						var obj:Null<Dynamic> = expr(e);
						if (obj == null) {
							if(s) return null;
							accessNull(e, f);
						}
						if (f == "bind" && Reflect.isFunction(obj))
							return bindFunction(obj, params);
						if (f == "match" && params.length == 1 && (obj is HEnumValue || Reflect.isEnumValue(obj))) {
							var old = declared.length;
							var matches = matchPatternValue(params[0], obj);
							restore(old);
							return matches;
						}
						final args = __getArgs();
						return fcall(obj, f, args, e);
					default:
						var fn:Dynamic = expr(e);
						final args = __getArgs();
						// @:callable support
						if (fn != null) {
							var r = tryCallable(fn, args);
							if (r != null) return r;
						} else
							error(ECustom('Cannot call ${Printer.toString(e)}, it is null'));
						return call(null, fn, args);
				}
			case EIf(econd, e1, e2):
				return if (expr(econd) == true) statement(e1, isStatement) else if (e2 == null) null else statement(e2, isStatement);
			case EWhile(econd, e):
				whileLoop(econd, e, isStatement);
				return null;
			case EDoWhile(econd, e):
				doWhileLoop(econd, e, isStatement);
				return null;
			case EFor(v, it, e, ithv):
				forLoop(v, it, e, ithv, isStatement);
				return null;
			case EBreak:
				if (!isStatement)
					throw SBreak;
				flow = FBreak;
				return null;
			case EContinue:
				if (!isStatement)
					throw SContinue;
				flow = FContinue;
				return null;
			case EReturn(e):
				returnValue = e == null ? null : expr(e);
				if (!isStatement)
					throw SReturn;
				flow = FReturn;
				return null;
			case EFunction(params, fexpr, name, _, isPublic, isStatic, isOverride, isPrivate, isFinal, isInline):
				var capturedLocals:Map<String, DeclaredVar> = [];
				var hasCaptured:Bool = false;
				for (k => e in locals)
					if (e != null && e.depth > 0) {
						capturedLocals.set(k, e);
						hasCaptured = true;
					}

				var me = this;
				var hasOpt = false, hasDefault = false, minParams = 0;
				for (p in params) {
					if (p.value != null)
						hasDefault = true;
					if (p.opt)
						hasOpt = true;
					else
						minParams++;
				}
				// The last one gets the others as an array, no matter how many there are
				final restIndex:Int = params.length > 0 && isRest(params[params.length - 1]) ? params.length - 1 : -1;
				if (restIndex >= 0) {
					hasOpt = true;
					if (!params[restIndex].opt)
						minParams--;
				}
				var reuseParamVars = !bodyHasFunctionLiteral(fexpr);
				var paramPool:Array<Array<DeclaredVar>> = [];
				var f = function(args:Array<Dynamic>) {
					if (me.locals == null || me.variables == null) return null;

					var rest:Array<Dynamic> = null;
					if (restIndex >= 0) {
						rest = args.slice(restIndex);
						args = args.slice(0, restIndex);
					}
					if (((args == null) ? 0 : args.length) != params.length) {
						if (args.length < minParams) {
							error(ECustom('${name ?? "This function"} needs ${minParams == 1 ? "1 argument" : '$minParams arguments'}, it got ${args.length}'));
						}
						// make sure mandatory args are forced
						var args2 = [];
						var extraParams = args.length - minParams;
						var pos = 0;
						for (p in params)
							if (p.opt) {
								if (extraParams > 0) {
									args2.push(args[pos++]);
									extraParams--;
								} else
									args2.push(null);
							} else
								args2.push(args[pos++]);
						args = args2;
					}
					if (rest != null)
						args[restIndex] = rest;
					var old = me.locals, depth = me.depth;
					me.depth++;
					var newLocals = me.localsPool.pop();
					if (newLocals == null) newLocals = new Map();
					if (hasCaptured)
						for (k => e in capturedLocals)
							newLocals.set(k, e);
					me.locals = newLocals;
					var pvs:Array<DeclaredVar> = null;
					if (reuseParamVars) {
						pvs = paramPool.pop();
						if (pvs == null) {
							pvs = [];
							for (p in params) pvs.push({r: null, depth: 0, isFinal: false});
						}
						for (i in 0...params.length) {
							var pv = pvs[i];
							pv.r = args[i];
							pv.depth = me.depth;
							me.locals.set(params[i].name, pv);
						}
					} else {
						for (i in 0...params.length)
							me.locals.set(params[i].name, {r: args[i], depth: me.depth, isFinal: false});
					}
					var r:Null<Dynamic> = null;
					var oldDecl:Int = declared.length;

					inline function __cleanupFrame() {
						this.restore(oldDecl);
						if (pvs != null) paramPool.push(pvs);
						newLocals.clear();
						me.localsPool.push(newLocals);
						me.locals = old;
						me.depth = depth;
					}

					try {
						if (hasDefault)
							for (i in 0...params.length)
								if (args[i] == null && params[i].value != null)
									me.locals.get(params[i].name).r = me.expr(params[i].value);
						r = me.exprReturn(fexpr);
					} catch (e:Dynamic) {
						__cleanupFrame();
						me.rethrow(e);
					}
					__cleanupFrame();
					return r;
				};
				var f = Reflect.makeVarArgs(f);
				if (name != null) {
					if (depth == 0) {
						// global function
						if(isStatic && allowStaticVariables) {
							staticVariables.set(name, f);
						} else if(isPublic && allowPublicVariables) {
							publicVariables.set(name, f);
						} else {
							variables.set(name, f);
						}
					} else {
						// function-in-function is a local function
						declared.push({n: name, old: locals.get(name), depth: depth});
						var ref:DeclaredVar = {r: f, depth: depth, isFinal: false};
						locals.set(name, ref);
						capturedLocals.set(name, ref); // allow self-recursion
						hasCaptured = true;
					}
				}
				return f;
			case EArrayDecl(arr, wantedType):
				var isMap:Bool = false;

				if (wantedType != null) {
					isMap = switch (wantedType) {
						case CTPath(["Map"], [_, _]): true;
						case CTPath(["StringMap"], [_]): true;
						case CTPath(["IntMap"], [_]): true;
						case CTPath(["ObjectMap"], [_]): true;
						case CTPath(["EnumMap"], [_]): true;
						default: false;
					};
				}

				if (!isMap && arr.length > 0) {
					isMap = Tools.expr(arr[0]).match(EBinop(OpArrowFn, _));
				}

				// TODO: separate this into a function
				if (isMap) {
					var keys:Array<Dynamic> = [];
					var values:Array<Dynamic> = [];

					for (e in arr) {
						switch (Tools.expr(e)) {
							case EBinop(OpArrowFn, eKey, eValue):
								keys.push(expr(eKey));
								values.push(expr(eValue));
							default:
								throw "=> expected";
						}
					}

					return makeMap(keys, values, wantedType);
				} else {
					var a = [];
					for (e in arr) {
						a.push(expr(e));
					}
					return a;
				}
			case EArray(e, index):
				var arr:Dynamic = expr(e);
				if(arr == null) error(ECustom('Cannot use [], ${Printer.toString(e)} is null'));
				var index:Dynamic = expr(index);
				var r = tryArrayAccessGet(arr, index);
				if (r != null) return r;
				if (isMap(arr)) {
					return getMapValue(getMap(arr), index);
				} else {
					return arr[index];
				}
			case ENew(cl, params, _):
				var a:Array<Dynamic> = (params.length > 0) ? makeArgs(params) : [];
				return cnew(cl, a);
			case EThrow(e):
				var thrown:Dynamic = expr(e);
				throw thrown is haxe.ValueException ? (cast thrown:haxe.ValueException).value : thrown;
			case ETry(e, catches):
				var old:Int = declared.length;
				var oldTry = inTry;
				var oldBlockDepth:Int = blockDepth;
				try {
					inTry = true;
					var v:Dynamic = statement(e, isStatement);
					restore(old);
					inTry = oldTry;
					return v;
				} catch (err:Stop) {
					inTry = oldTry;
					throw err;
				} catch (err:Dynamic) {
					restore(old);
					blockDepth = oldBlockDepth;
					inTry = oldTry;
					for(c in catches) {
						if(c.t != null) {
							var typeName = switch(c.t) {
								case CTPath(path, _): path.join(".");
								default: null;
							}
							if(typeName == "Exception" || typeName == "haxe.Exception" || typeName == "haxe.ValueException") {
								if(!(err is Exception))
									err = @:privateAccess Exception.caught(err);
							} else if(!isCaught(err, typeName))
								continue;
						}
						declared.push({n: c.v, old: locals.get(c.v), depth: depth});
						locals.set(c.v, {r: err, depth: innerDepth(), isFinal: false});
						var v:Dynamic = statement(c.expr, isStatement);
						restore(old);
						return v;
					}
					throw err;
				}
			case EObject(fl):
				var o = {};
				for (f in fl)
					UnsafeReflect.setField(o, f.name, expr(f.e));
				return o;
			case ETernary(econd, e1, e2):
				return if (expr(econd) == true) expr(e1) else expr(e2);
			case ESwitch(e, cases, def):
				var old:Int = declared.length;
				var val:Dynamic = expr(e);
				var match = false;
				for (c in cases) {
					var caseOld = declared.length;
					for (v in c.values) {
						if (matchPatternValue(v, val)) {
							match = true;
							break;
						}
						restore(caseOld);
					}
					
					if (match) {
						if(c.guard != null) {
							if(!expr(c.guard)) {
								match = false;
								restore(caseOld);
							}
						}
					}
					if (match) {
						val = statement(c.expr, isStatement);
						break;
					}
				}
				if (!match)
					val = def == null ? null : statement(def, isStatement);
				restore(old);
				return val;
			case EMeta(":mapOf", args, e):
				var pairs:Array<Array<Dynamic>> = expr(e);
				var type = args.length == 0 ? null : switch (Tools.expr(args[0])) {
					case ECheckType(_, t): t;
					default: null;
				}
				return makeMap([for (p in pairs) p[0]], [for (p in pairs) p[1]], type);
			case EMeta(a, b, e):
				var oldAccessor = isBypassAccessor;
				if(a == ":bypassAccessor") {
					isBypassAccessor = true;
				}
				var metaName = (a.charCodeAt(0) == ':'.code) ? a.substr(1) : a;
				var val:Dynamic = null;
				try {
					val = expr(e);
				} catch(err:Dynamic) {
					isBypassAccessor = oldAccessor;
					rethrow(err);
				}
				if(UnsafeReflect.isObject(val)) {
					try {
						var metas:Array<Dynamic> = UnsafeReflect.field(val, "__metas");
						if(metas == null) {
							metas = [];
							UnsafeReflect.setField(val, "__metas", metas);
						}
						var metaParams:Array<Dynamic> = null;
						if(b != null) {
							metaParams = [];
							for(p in b) metaParams.push(expr(p));
						}
						metas.push({ name: metaName, params: metaParams });
					} catch(e:Dynamic) {}
				}
				isBypassAccessor = oldAccessor;
				return val;
			case ECheckType(e, _):
				return expr(e);
			case ECast(e, t):
				var val = expr(e);
				if (t != null) {
					var targetType = new Printer().typeToString(t);
					var converted = tryConvertTo(val, targetType);
					if (converted != null) return converted;
					if (customClasses.exists(targetType)) {
						var converted2 = tryConvertFrom(customClasses.get(targetType), val);
						if (converted2 != null) return converted2;
					}
				}
				if(val is CustomClass && (cast val:CustomClass).hasSuperClass)
					val = (cast val:CustomClass).getSuperclass();
				return val;
		}
		return null;
	}

	inline function doWhileLoop(econd:Expr, e:Expr, isStatement:Bool):Void {
		var old = declared.length;
		do {
			if (!loopBody(e, isStatement))
				break;
		} while (expr(econd) == true);
		restore(old);
	}

	inline function whileLoop(econd:Expr, e:Expr, isStatement:Bool):Void {
		var old = declared.length;
		while (expr(econd) == true) {
			if (!loopBody(e, isStatement))
				break;
		}
		restore(old);
	}

	/** Attempts to write `value` to the cached location of `id`. Returns false if there is no usable cached location (caller falls back to the slow path). **/
	function cachedSet(id:String, value:Dynamic):Bool {
		if (!cacheValid) return false;
		var loc = varLocationCache.get(id);
		if (loc == null) return false;
		switch (loc) {
			case VGlobal:
				var cur = variables.get(id);
				if (cur is Property) (cast cur:Property).set(value, isBypassAccessor);
				else variables.set(id, value);
			case VPublic:
				var cur = publicVariables.get(id);
				if (cur is Property) (cast cur:Property).set(value, isBypassAccessor);
				else publicVariables.set(id, value);
			case VStatic:
				var cur = staticVariables.get(id);
				if (cur is Property) (cast cur:Property).set(value, isBypassAccessor);
				else staticVariables.set(id, value);
			case VClassStatic: __staticOwner.setField(id, value);
			case VScriptObject:
				if (_scriptObjectType == SObject || isBypassAccessor)
					UnsafeReflect.setField(scriptObject, id, value);
				else
					UnsafeReflect.setProperty(scriptObject, id, value);
			case VCustomClassBypass:
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				obj.__allowSetGet = false;
				obj.hset(id, value);
				obj.__allowSetGet = true;
			case VCustomClass:
				(cast scriptObject:IHScriptCustomAccessBehaviour).hset(id, value);
			case VAccessBehaviourBypass:
				var obj:IHScriptCustomAccessBehaviour = cast scriptObject;
				obj.__allowSetGet = false;
				obj.hset(id, value);
				obj.__allowSetGet = true;
			case VAccessBehaviour:
				(cast scriptObject:IHScriptCustomAccessBehaviour).hset(id, value);
			case VBehaviourClass:
				(cast scriptObject:IHScriptCustomBehaviour).hset(id, value);
			case VScriptObjectGetter, VNotFound:
				return false;
		}
		return true;
	}

	/** What a name is in the script. Not with `??`, C++ would take the type of the class for both sides. **/
	function getScriptType(name:String):Dynamic {
		var type:Dynamic = customClasses.get(name);
		if (type == null)
			type = variables.get(name);
		return type;
	}

	/** If a `catch` with this type is for the error. An unknown type gets everything. **/
	function isCaught(err:Dynamic, typeName:Null<String>):Bool {
		switch (typeName) {
			case null | "Dynamic" | "Any": return true;
			case "Int": return err is Int;
			case "Float": return err is Float;
			case "Bool": return err is Bool;
			default:
		}
		var type:Dynamic = getScriptType(typeName);
		if (type == null)
			type = Tools.safeResolveClass(typeName);
		return !(type is Class || type is CustomClassHandler || type is HInterface) || isInstance(err, type);
	}

	/** What a field of a class has without a value. **/
	static function defaultOf(t:CType):Dynamic {
		return t == null ? null : switch (t) {
			case CTPath(["Int"] | ["Float"], _): 0;
			case CTPath(["Bool"], _): false;
			default: null;
		}
	}

	/** Loops through an object of a script class. **/
	function classIterator(object:CustomClass, allowKeyValue:Bool):Iterator<Dynamic> {
		inline function has(name:String)
			return object.hasField(name) || object.superHasField(name);
		if (allowKeyValue && has("keyValueIterator"))
			return makeIterator(call(object, object.hget("keyValueIterator"), _EMPTY_ARGS), true);
		if (has("hasNext") && has("next"))
			return {hasNext: object.hget("hasNext"), next: object.hget("next")};
		if (!has("iterator"))
			error(EInvalidIterator(object.className));
		return makeIterator(call(object, object.hget("iterator"), _EMPTY_ARGS));
	}

	function makeIterator(v:Dynamic, ?allowKeyValue = false):Iterator<Dynamic> {
		// prevents a null obj reference.
		if(v == null) error(EInvalidIterator(v));
		if(v is CustomClass) return classIterator(cast v, allowKeyValue);

		#if (js || cpp)
		if(v is Array) {
			return allowKeyValue ? (v:Array<Dynamic>).keyValueIterator() : (v:Array<Dynamic>).iterator();
		}
		#end
		#if js
		// don't use try/catch (very slow)
		if(allowKeyValue && v.keyValueIterator != null)
			v = v.keyValueIterator();
		else if (v.iterator != null)
			v = v.iterator();
		#else
		if(allowKeyValue) 
			try v = v.keyValueIterator() catch (e:Dynamic) {};

		if(v.hasNext == null || v.next == null) 
			try v = v.iterator() catch (e:Dynamic) {};
		
		#end
		if (v.hasNext == null || v.next == null) error(EInvalidIterator(v));
		return v;
	}

	static function isRest(param:Argument):Bool {
		return param.t != null && switch (param.t) {
			case CTPath(["Rest"] | ["haxe", "Rest"], _): true;
			default: false;
		}
	}

	/** `func.bind(a, _, b)`, `_` is for what it's called with later. **/
	function bindFunction(func:Dynamic, params:Array<Expr>):Dynamic {
		var holes:Array<Int> = [];
		var bound:Array<Dynamic> = [];
		for (i => p in params) {
			if (Tools.expr(p).match(EIdent("_"))) {
				holes.push(i);
				bound.push(null);
			} else
				bound.push(expr(p));
		}
		return Reflect.makeVarArgs(function(args:Array<Dynamic>):Dynamic {
			var all:Array<Dynamic> = bound.copy();
			for (i => hole in holes)
				all[hole] = args[i];
			return call(null, func, all.concat(args.slice(holes.length)));
		});
	}

	inline function makeArgs(params:Array<Expr>):Array<Dynamic> {
		var args:Array<Dynamic> = [];
		#if cpp
		untyped __cpp__('{0}->reserve({1}->length)', args, params);
		#end
		for (p in params) {
			switch (Tools.expr(p)) {
				case EMeta(":spread", _, e):
					for (v in makeIterator(expr(e)))
						args.push(v);
					continue;
				default:
			}
			var v:Dynamic = expr(p);
			if(v is CustomClass && (cast v:CustomClass).hasSuperClass) {
				v = (cast v:CustomClass).getSuperclass();
			}
			args.push(v);
		}

		return args;
	}

	inline function forLoop(n:String, it:Expr, e:Expr, ithv:String, isStatement:Bool):Void {
		var isKeyValue = ithv != null;
		var old = declared.length;
		if(isKeyValue)
			declared.push({n: ithv, old: locals.get(ithv), depth: depth});
		declared.push({n: n, old: locals.get(n), depth: depth});
		var it:Iterator<Dynamic> = makeIterator(expr(it), isKeyValue);
		#if !hl
		var _hasNext = it.hasNext;
		var _next = it.next;
		#end
		var varDepth:Int = innerDepth();
		var reuseVar = !bodyHasFunctionLiteral(e);
		var kvDecl:DeclaredVar = null;
		var varDecl:DeclaredVar = null;
		if (reuseVar) {
			if (isKeyValue) kvDecl = {r: null, depth: varDepth, isFinal: false};
			varDecl = {r: null, depth: varDepth, isFinal: false};
		}
		while (#if hl it.hasNext() #else _hasNext() #end) {
			var next:Dynamic = #if hl it.next() #else _next() #end ;
			if (isKeyValue) {
				if (reuseVar) {
					kvDecl.r = next.key;
					locals.set(ithv, kvDecl);
					varDecl.r = next.value;
					locals.set(n, varDecl);
				} else {
					locals.set(ithv, {r: next.key, depth: varDepth, isFinal: false});
					locals.set(n, {r: next.value, depth: varDepth, isFinal: false});
				}
			} else {
				if (reuseVar) {
					varDecl.r = next;
					locals.set(n, varDecl);
				} else
					locals.set(n, {r: next, depth: varDepth, isFinal: false});
			}
			if (!loopBody(e, isStatement))
				break;
		}
		restore(old);
	}

	/** Evaluates a loop body and returns whether the loop goes on, without allocating a closure per iteration. **/
	function loopBody(e:Expr, isStatement:Bool):Bool {
		var old:Int = declared.length;
		var oldBlockDepth:Int = blockDepth;
		try {
			statement(e);
			if (flow != FNone) {
				if (flow == FReturn) {
					if (isStatement)
						return false;
					flow = FNone;
					throw SReturn;
				}
				var goesOn:Bool = flow == FContinue;
				flow = FNone;
				return goesOn;
			}
		} catch (err:Stop) {
			restore(old);
			blockDepth = oldBlockDepth;
			switch (err) {
				case SContinue:
				case SBreak:
					return false;
				case SReturn:
					throw err;
			}
		}
		return true;
	}

	function bodyHasFunctionLiteral(e:Expr):Bool {
		var cached = __bodyHasFnCache.get(e);
		if (cached != null) return cached;
		var found = true;
		try {
			found = walkHasFunctionLiteral(e);
		} catch (err:Dynamic) {
			found = true;
		}
		__bodyHasFnCache.set(e, found);
		return found;
	}

	static function walkHasFunctionLiteral(e:Expr):Bool {
		return switch (Tools.expr(e)) {
			case EFunction(_, _, _, _, _, _, _, _, _, _): true;
			case EConst(_) | EIdent(_) | EBreak | EContinue | EPackage(_) | ERegex(_, _) | EImport(_, _, _, _): false;
			case EInterface(_, _, _) | ETypedef(_, _): false;
			case EVar(_, _, ev, _, _, _, _, _, _, _): ev != null && walkHasFunctionLiteral(ev);
			case EParent(x) | EUnop(_, _, x) | EThrow(x) | EMeta(_, _, x) | ECast(x, _):
				walkHasFunctionLiteral(x);
			case EReturn(x) | ECheckType(x, _): x != null && walkHasFunctionLiteral(x);
			case EBlock(exprs) | EArrayDecl(exprs, _):
				for (x in exprs) if (walkHasFunctionLiteral(x)) return true;
				false;
			case EField(x, _, _) | EArray(x, _): walkHasFunctionLiteral(x);
			case EBinop(_, e1, e2): walkHasFunctionLiteral(e1) || walkHasFunctionLiteral(e2);
			case ECall(x, params):
				if (walkHasFunctionLiteral(x)) return true;
				for (p in params) if (walkHasFunctionLiteral(p)) return true;
				false;
			case EIf(cond, e1, e2):
				walkHasFunctionLiteral(cond) || walkHasFunctionLiteral(e1) || (e2 != null && walkHasFunctionLiteral(e2));
			case EWhile(cond, x) | EDoWhile(cond, x): walkHasFunctionLiteral(cond) || walkHasFunctionLiteral(x);
			case EFor(_, it, x, _): walkHasFunctionLiteral(it) || walkHasFunctionLiteral(x);
			case ENew(_, params, _):
				for (p in params) if (walkHasFunctionLiteral(p)) return true;
				false;
			case ETry(x, catches):
				if (walkHasFunctionLiteral(x)) return true;
				for (c in catches) if (walkHasFunctionLiteral(c.expr)) return true;
				false;
			case EObject(fl):
				for (fi in fl) if (walkHasFunctionLiteral(fi.e)) return true;
				false;
			case ETernary(cond, e1, e2):
				walkHasFunctionLiteral(cond) || walkHasFunctionLiteral(e1) || walkHasFunctionLiteral(e2);
			case ESwitch(x, cases, def):
				if (walkHasFunctionLiteral(x)) return true;
				for (c in cases) {
					for (v in c.values) if (walkHasFunctionLiteral(v)) return true;
					if (c.guard != null && walkHasFunctionLiteral(c.guard)) return true;
					if (walkHasFunctionLiteral(c.expr)) return true;
				}
				def != null && walkHasFunctionLiteral(def);
			case EEnum(en, _):
				for (f in en.fields)
					if (f.value != null && walkHasFunctionLiteral(f.value)) return true;
				en.functions != null && en.functions.length > 0;
			case EClass(_, _, _, _, _, _): false; // class fields execute in a separate CustomClass interp
			case EAbstract(_, _, _): true; // conservative: abstract members may close over locals
		}
	}

	/** Makes the map that fits the keys, or the type that was asked for. **/
	function makeMap(keys:Array<Dynamic>, values:Array<Dynamic>, wantedType:Null<CType>):Dynamic {
		var isAllString:Bool = true;
		var isAllInt:Bool = true;
		var isAllObject:Bool = true;
		var isAllEnum:Bool = true;

		for (key in keys) {
			isAllString = isAllString && (key is String);
			isAllInt = isAllInt && (key is Int);
			isAllObject = isAllObject && Reflect.isObject(key);
			isAllEnum = isAllEnum && Reflect.isEnumValue(key);
		}

		if (wantedType != null) {
			isAllString = isAllString && (
				wantedType.match(CTPath(["Map"], [CTPath(["String"], _), _])) || wantedType.match(CTPath(["StringMap"], [_]))
			);
			isAllInt = isAllInt && (
				wantedType.match(CTPath(["Map"], [CTPath(["Int"], _), _])) || wantedType.match(CTPath(["IntMap"], [_]))
			);
			isAllObject = isAllObject && (
				wantedType.match(CTPath(["Map"], [CTPath(["Dynamic"], _), _])) || wantedType.match(CTPath(["ObjectMap"], [_, _]))
			);
			isAllEnum = isAllEnum && (
				wantedType.match(CTPath(["Map"], [CTPath(["Enum"], _), _])) || wantedType.match(CTPath(["EnumMap"], [_, _]))
			);

			if (!isAllString && !isAllInt && !isAllObject && !isAllEnum) {
				isAllObject = true; // Assume dynamic
				//throw "Unknown Type Key";
			}
		}

		var map:Dynamic = {
			if (isAllInt)
				new haxe.ds.IntMap<Dynamic>();
			else if (isAllString)
				new haxe.ds.StringMap<Dynamic>();
			else if (isAllEnum)
				new haxe.ds.EnumValueMap<Dynamic, Dynamic>();
			else if (isAllObject)
				new haxe.ds.ObjectMap<Dynamic, Dynamic>();
			else
				throw 'Unknown Type Key';
		}
		for (n in 0...keys.length) {
			setMapValue(getMap(map), keys[n], values[n]);
		}
		return map;
	}

	inline function isMap(o:Dynamic):Bool {
		return (o is IMap);
	}

	inline function getMap(map:Dynamic):IMap<Dynamic, Dynamic> {
		return cast map;
	}

	inline function getMapValue(map:IMap<Dynamic, Dynamic>, key:Dynamic):Dynamic {
		return map.get(key);
	}

	inline function setMapValue(map:IMap<Dynamic, Dynamic>, key:Dynamic, value:Dynamic):Void {
		map.set(key, value);
	}

	public static var getRedirects:Map<String, Dynamic->String->Dynamic> = [];
	public static var setRedirects:Map<String, Dynamic->String->Dynamic->Dynamic> = [];

	private static var _getRedirect:Dynamic->String->Dynamic;
	private static var _setRedirect:Dynamic->String->Dynamic->Dynamic;

	public var useRedirects:Bool = false;

	static function getClassType(o:Dynamic, ?cls:Class<Any>):Null<String> {
		return switch (Type.typeof(o)) {
			case TNull: "Null";
			case TInt: "Int";
			case TFloat: "Float";
			case TBool: "Bool";
			case _:
				if (cls == null)
					cls = Type.getClass(o);
				cls != null ? Type.getClassName(cls) : null;
		};
	}

	function getExprPath(e:Expr):Null<String> {
		switch(Tools.expr(e)) {
			case EIdent(id):
				return id;
			case EField(e2, f, _):
				var parent = getExprPath(e2);
				if(parent != null)
					return parent + "." + f;
				return null;
			default:
				return null;
		}
	}

	static final _TYPE_PATH_NEG:{} = {};

	#if hscriptPos
	function getFieldPathInfo(e:Expr, f:String, node:Expr):Null<{path:String, fullPath:String}> {
		var info = __fieldPathCache.get(node);
		if (info != null) return info;
		var path = getExprPath(e);
		if (path == null) return null;
		info = {path: path, fullPath: path + "." + f};
		__fieldPathCache.set(node, info);
		return info;
	}
	#else
	function getFieldPathInfo(e:Expr, f:String, node:Dynamic):Null<{path:String, fullPath:String}> {
		var path = getExprPath(e);
		if (path == null) return null;
		return {path: path, fullPath: path + "." + f};
	}
	#end

	function resolveFieldTypeCached(fullPath:String):Dynamic {
		var cached = __fieldTypeCache.get(fullPath);
		if (cached != null)
			return cached == _TYPE_PATH_NEG ? null : cached;
		if (isBlocked(fullPath))
			return null;
		var cl:Dynamic = Tools.safeResolveClass(fullPath);
		if (cl == null)
			cl = Tools.safeResolveEnum(fullPath);
		__fieldTypeCache.set(fullPath, cl != null ? cl : _TYPE_PATH_NEG);
		return cl;
	}

	static var __behaviourKindCache:ObjectMap<Dynamic, Int> = new ObjectMap<Dynamic, Int>();

	static function behaviourKindOf(o:Dynamic):Int {
		var cls:Null<Class<Dynamic>> = Type.getClass(o);
		if (cls == null) {
			if (o is IHScriptCustomAccessBehaviour) return 1;
			if (o is IHScriptCustomBehaviour) return 2;
			return 0;
		}
		var kind = __behaviourKindCache.get(cls);
		if (kind != null) return kind;
		kind = (o is IHScriptCustomAccessBehaviour) ? 1 : ((o is IHScriptCustomBehaviour) ? 2 : 0);
		__behaviourKindCache.set(cls, kind);
		return kind;
	}

	function get(o:Dynamic, f:String):Dynamic {
		if (o == null)
			error(EInvalidAccess(f));

		// @:deprecated warning
		try {
			var fieldMetas:Array<Dynamic> = cast UnsafeReflect.field(o, metaFieldName(f));
			if (fieldMetas != null) {
				for (m in fieldMetas) {
					if (m.name == "deprecated") {
						var msg = m.params != null && m.params.length > 0 ? m.params[0] : "";
						warn(ECustom('Field "$f" is deprecated${msg != "" ? ": " + msg : ""}'));
					}
				}
			}
		} catch(e:Dynamic) {}

		var cls:Null<Class<Dynamic>> = useRedirects ? Type.getClass(o) : null;
		if (useRedirects && {
			var cl:Null<String> = getClassType(o, cls);
			cl != null && getRedirects.exists(cl) && (_getRedirect = getRedirects[cl]) != null;
		}) {
			return _getRedirect(o, f);
		}
		
		switch (behaviourKindOf(o)) {
			case 1:
				var obj:IHScriptCustomAccessBehaviour = cast o;
				if(isBypassAccessor) {
					obj.__allowSetGet = false;
					var res = obj.hget(f);
					obj.__allowSetGet = true;
					return res;
				}
				return obj.hget(f);
			case 2:
				var obj:IHScriptCustomBehaviour = cast o;
				return obj.hget(f);
		}
		var v:Null<Dynamic> = null;
		if(isBypassAccessor) {
			#if cpp
			v = untyped __cpp__('{0}->__Field({1}, ::hx::paccNever)', o, f);
			if (v == null && useRedirects)
				v = Reflect.field(cls, f);
			#else
			if ((v = UnsafeReflect.field(o, f)) == null && useRedirects)
				v = Reflect.field(cls, f);
			#end
		}

		if(v == null) {
			#if php
			// https://github.com/HaxeFoundation/haxe/issues/4915
			try {
				if ((v = UnsafeReflect.getProperty(o, f)) == null && useRedirects)
					v = Reflect.getProperty(cls, f);
			}
			catch(e:Dynamic) {
				if ((v = UnsafeReflect.field(o, f)) == null && useRedirects)
					v = Reflect.field(cls, f);
			}
			#else
			if ((v = UnsafeReflect.getProperty(o, f)) == null && useRedirects)
				v = Reflect.getProperty(cls, f);
			#end
		}

		// @:resolve fallback: try resolve if still null
		if (v == null) {
			v = tryResolve(o, f);
			if (v == null) v = getHidden(o, f);
		}

		return v;
	}

	function set(o:Dynamic, f:String, v:Dynamic):Dynamic {
		if (o == null)
			error(EInvalidAccess(f));

		// @:const check
		try {
			var fieldMetas:Array<Dynamic> = cast UnsafeReflect.field(o, metaFieldName(f));
			if (fieldMetas != null) {
				for (m in fieldMetas) {
					if (m.name == "const" || m.name == ":const") {
						error(ECustom('Cannot modify constant field "$f"'));
					}
				}
			}
		} catch(e:Dynamic) {}
		// also check @:const on object's global metas
		var metas:Array<Dynamic> = getMetas(o);
		if (metas != null) {
			var fmeta = getMeta(o, "const_" + f);
			if (fmeta != null) error(ECustom('Cannot modify constant field "$f"'));
		}

		if (useRedirects && {
			var cl:Null<String> = getClassType(o);
			cl != null && setRedirects.exists(cl) && (_setRedirect = setRedirects[cl]) != null;
		})
			return _setRedirect(o, f, v);
		
		switch (behaviourKindOf(o)) {
			case 1:
				var obj:IHScriptCustomAccessBehaviour = cast o;
				if(isBypassAccessor) {
					obj.__allowSetGet = false;
					var res = obj.hset(f, v);
					obj.__allowSetGet = true;
					return res;
				}
				return obj.hset(f, v);
			case 2:
				var obj:IHScriptCustomBehaviour = cast o;
				return obj.hset(f, v);
		}

		// Can use unsafe reflect here, since we checked for null above
		#if cpp
		if(isBypassAccessor) {
			untyped __cpp__('{0}->__SetField({1}, {2}, ::hx::paccNever)', o, f, v);
		} else {
			untyped __cpp__('{0}->__SetField({1}, {2}, ::hx::paccAlways)', o, f, v);
		}
		#else
		if(isBypassAccessor) {
			UnsafeReflect.setField(o, f, v);
		} else {
			UnsafeReflect.setProperty(o, f, v);
		}
		#end
		return v;
	}

	// STATIC EXTENSION ("USING")

	// Real class static extension
	function setUsing(name:String, obj:Dynamic) {
		if (usingHandler.entryExists(name)) return;
		if (UsingHandler.defaultExtension.exists(name)) {
			var us:UsingEntry = UsingHandler.defaultExtension.get(name);
			usingHandler.usingEntries.set(name, us);
			usingHandler.hasUsingEntries = true;
			return;
		}
		if (obj == null) error(ECustom("Unknown using class " + name));

		var fn:Dynamic->String->Array<Dynamic>->Dynamic = null;
		var fields:Array<String> = [];
		var cls = obj;

		switch (Type.typeof(cls)) {
			case TClass(c):
				fields = Type.getClassFields(c);
			case TObject:
				fields = Reflect.fields(cls);
			default:
				error(ECustom('$name is not a class'));
		}

		fn = function(o:Dynamic, f:String, args:Array<Dynamic>) {
			var field = Reflect.field(cls, f);
			if (field == null || !Reflect.isFunction(field))
				return null;

			// invalid if the function has no arguments
			var totalArgs = Tools.argCount(field);
			if (totalArgs == 0)
				return null;

			return UnsafeReflect.callMethodUnsafe(cls, field, [o].concat(args));
		}

		if(fn != null) usingHandler.registerEntry(name, fn, fields);
	}

	// Custom Class Static Extension
	@:access(hscript.CustomClassHandler)
	function setCustomClassUsing(name:String, cls:CustomClassHandler) {
		if (usingHandler.entryExists(name)) return;

		var fn:Dynamic->String->Array<Dynamic> -> Dynamic;
		var customClass:CustomClassHandler = cls;
		var fields:Array<String> = customClass.__staticFields.copy();

		fn = function(o:Dynamic, f:String, args:Array<Dynamic>):Dynamic {
			if (customClass.isNoUsing(f))
				return null;
			var field:Dynamic = customClass.getField(f);
			if (field == null || !Reflect.isFunction(field))
				return null;
			/*
			var totalArgs:Int = Tools.argCount(field);
			if (totalArgs == 0)
				return null;
			 */
			return UnsafeReflect.callMethodUnsafe(null, field, [o].concat(args));
		}

		usingHandler.registerEntry(name, fn, fields);
	}

	// Functions that the shadow class doesn't override are the original ones already
	function getSuperFunction(superCls:Dynamic, f:String):Dynamic {
		final func:Dynamic = UnsafeReflect.field(superCls, '_HX_SUPER__$f') ?? UnsafeReflect.field(superCls, f);
		if(func == null) error(ECustom('Cannot call super.$f, it does not exist'));
		return func;
	}

	function fcall(o:Dynamic, f:String, args:Array<Dynamic>, ?of:Expr):Dynamic {
		// Custom logic to handle super calls to prevent infinite recursion
		if(inCustomClass) {
			var superCls:Dynamic = scriptObject.__superClass;
			if (o == superCls) {
				if (superCls is CustomClass)
					return (cast superCls:CustomClass).call(f, args, true);
				else
					return UnsafeReflect.callMethodUnsafe(superCls, getSuperFunction(superCls, f), args);
			}
			if (superCls is CustomClass) {
				superCls = (cast superCls:CustomClass).__superClass;
				while (superCls != null) {
					if (o == superCls) {
						if (superCls is CustomClass)
							return (cast superCls:CustomClass).call(f, args, true);
						else
							return UnsafeReflect.callMethodUnsafe(superCls, getSuperFunction(superCls, f), args);
					}
					superCls = (superCls is CustomClass) ? (cast superCls:CustomClass).__superClass : null;
				}
			}
		}

		if ((o == Std || o == Type) && args.length > 0) {
			var result:Dynamic = callReflection(f, args);
			if (result != _ASSIGN_FALLBACK)
				return result;
		}

		if (usingHandler.hasUsingEntries) { // If is not empty
			var v:Dynamic = null;
			var cls = Type.getClass(o);
			var clsName:String = o is CustomClassHandler ? cast(o, CustomClassHandler).name : cls == null ? null : Type.getClassName(cls);
			// TODO: optimize this
			if(clsName == null || !usingHandler.entryExists(clsName)) {
				for (n => us in usingHandler.usingEntries) {
					if (us.hasField(f)) {
						v = us.call(o, f, args);
						if (v != null)
							return v;
					}
				}
			}
			
		}

		var func = get(o, f);
		// Workaround for an HTML5-specific issue.
		// https://github.com/HaxeFoundation/haxe/issues/11298
		#if js
		if (func == null && f == "contains") {
			func = get(o, "includes");
		}
		#end

		if (func == null) {
			// The others are kept as an array
			if (f == "toArray" && o is Array)
				return (o:Array<Dynamic>).copy();
			var message = 'Cannot call ${of != null ? Printer.toString(of) + '.' : ''}$f, it does not exist or is null';
			#if hscriptPos
			if (of != null)
				curExpr = of;
			throw makeError(ECustom(message), () -> ErrorTools.didYouMean(f, ErrorTools.fieldsOf(o)));
			#else
			error(ECustom(message));
			#end
		}

		return call(o, func, args);
	}

	/** Says what was null, as only the name of the field does not help much. **/
	function accessNull(e:Expr, f:String):Void {
		var message = 'Cannot get $f, ${Printer.toString(e)} is null';
		#if hscriptPos
		// Maybe it's null as its own name is wrong
		var owner:Dynamic = null, name:String = null;
		switch (Tools.expr(e)) {
			case EField(e2, f2, _) if (getExprPath(e2) != null):
				owner = try expr(e2) catch (_:Dynamic) null;
				name = f2;
			default:
		}
		curExpr = e;
		throw makeError(ECustom(message), () -> {
			var names = ErrorTools.fieldsOf(owner);
			return names.contains(name) ? null : ErrorTools.didYouMean(name, names);
		});
		#else
		error(ECustom(message));
		#end
	}

	inline function call(o:Dynamic, f:Dynamic, args:Array<Dynamic>):Dynamic {
		return UnsafeReflect.callMethodSafe(o, f, args);
	}

	function cnew(cl:String, args:Array<Dynamic>):Dynamic {
		// The names of the script go first, the program can have a class with the same one
		var c:Dynamic = getScriptType(cl);
		if (c == null && !isBlocked(cl))
			c = Tools.safeResolveClass(cl);
		if (c == null)
			c = resolve(cl, false);
		if (c == null) {
			#if hscriptPos
			throw makeError(EInvalidClass(cl), () -> ErrorTools.findImport(cl) ?? ErrorTools.didYouMean(cl, getNames()));
			#else
			error(EInvalidClass(cl));
			#end
		}
		if (c is IHScriptCustomConstructor)
			return cast(c, IHScriptCustomConstructor).hnew(args);
		if(UnsafeReflect.isObject(c) && Reflect.isFunction(c.hnew))
			return c.hnew(args);
		// @:structInit: if class has this metadata and single arg is an object,
		// create instance then copy fields from the object
		if (args.length == 1 && UnsafeReflect.isObject(args[0])) {
			try {
				var metas:Array<Dynamic> = cast UnsafeReflect.field(c, "__metas");
				if (metas != null) {
					for (m in metas) {
						if (m.name == "structInit" || m.name == ":structInit") {
							var instance = Type.createEmptyInstance(c);
							for (f in Reflect.fields(args[0]))
								UnsafeReflect.setField(instance, f, Reflect.field(args[0], f));
							return instance;
						}
					}
				}
			} catch(e:Dynamic) {}
		}
		return Type.createInstance(c, args);
	}
}
