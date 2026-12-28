// tho <số giây thở> <số giây chờ mở nắp>
import Foundation
import IOKit
setvbuf(stdout,nil,_IONBF,0)
dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness",RTLD_NOW)
let k=(NSClassFromString("KeyboardBrightnessClient") as! NSObject.Type).init()
let id=((k.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))!.takeRetainedValue() as! [NSNumber]).first!).uint64Value
func imp<T>(_ s:String,_ t:T.Type)->(T,Selector){ let q=NSSelectorFromString(s); return (unsafeBitCast(k.method(for:q),to:t),q) }
func num(_ s:String)->Float{ let (f,q)=imp(s,(@convention(c)(AnyObject,Selector,UInt64)->Float).self); return f(k,q,id) }
func yes(_ s:String)->Bool{ let (f,q)=imp(s,(@convention(c)(AnyObject,Selector,UInt64)->Bool).self); return f(k,q,id) }
func auto(_ on:Bool){ let (f,q)=imp("enableAutoBrightness:forKeyboard:",(@convention(c)(AnyObject,Selector,Bool,UInt64)->Bool).self); _=f(k,q,on,id) }
func fade(_ v:Float,_ ms:Int32,_ keep:Bool)->Bool{ let (f,q)=imp("setBrightness:fadeSpeed:commit:forKeyboard:",(@convention(c)(AnyObject,Selector,Float,Int32,Bool,UInt64)->Bool).self); return f(k,q,v,ms,keep,id) }
func closed()->Bool{ let s=IOServiceGetMatchingService(kIOMainPortDefault,IOServiceMatching("IOPMrootDomain")); defer{IOObjectRelease(s)}; return IORegistryEntryCreateCFProperty(s,"AppleClamshellState" as CFString,nil,0)?.takeRetainedValue() as? Bool ?? false }
func state(_ s:String){ print(s,"| sáng",num("brightnessForKeyboard:"),"mức đèn",num("backlightLevelForKeyboard:"),"tự động",yes("isAutoBrightnessEnabledForKeyboard:"),"bị chặn",yes("isBacklightSuppressedOnKeyboard:")) }
let secs=Double(CommandLine.arguments[1])!, limit=Double(CommandLine.arguments[2])!
if limit>0 { let t=Date(); while closed() { if Date().timeIntervalSince(t)>limit { print("nắp vẫn gập, thôi chờ"); exit(3) }; sleep(1) }; print("nắp đã mở, 4 giây nữa bắt đầu"); sleep(4) }
let old=num("brightnessForKeyboard:"), wasAuto=yes("isAutoBrightnessEnabledForKeyboard:"); state("trước")
func back(){ _=fade(old,300,false); auto(wasAuto) }
signal(SIGINT){ _ in back(); exit(1) }; signal(SIGTERM){ _ in back(); exit(1) }
auto(false); var a=rusage(),b=rusage(); getrusage(RUSAGE_SELF,&a); let t0=Date(); var up=true,i=0
while Date().timeIntervalSince(t0)<secs { let r=fade(up ? 1 : 0.04,1300,false); usleep(700_000); if i<4 { state("  \(up ? "sáng lên" : "tối đi") lệnh nhận: \(r)") }; usleep(750_000); up.toggle(); i+=1 }
getrusage(RUSAGE_SELF,&b); func c(_ r:rusage)->Double{ Double(r.ru_utime.tv_sec+r.ru_stime.tv_sec)+Double(r.ru_utime.tv_usec+r.ru_stime.tv_usec)/1e6 }
back(); usleep(700_000); state("sau"); print(String(format:"CPU %.3f%%",(c(b)-c(a))/Date().timeIntervalSince(t0)*100))
