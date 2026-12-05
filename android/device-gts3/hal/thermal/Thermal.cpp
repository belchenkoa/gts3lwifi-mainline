// SPDX-License-Identifier: Apache-2.0
#include <aidl/android/hardware/thermal/BnThermal.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>
#include <android/binder_ibinder.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <limits>
#include <map>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace t = aidl::android::hardware::thermal;
namespace fs = std::filesystem;
using ndk::ScopedAStatus;
using namespace std::chrono_literals;
namespace {
std::string read(const fs::path& p) {
    std::ifstream f(p);
    std::string s;
    std::getline(f,s);
    return s;
}
std::optional<long> number(const fs::path& p) {
    try {
        auto s=read(p); size_t n=0;
        long v=std::stol(s,&n);
        if(n!=s.size()) return {};
        return v;
    } catch (...) { return {}; }
}
std::vector<fs::path> nodes(const std::string& prefix) {
    std::vector<fs::path> out;
    std::error_code ec;
    for(fs::directory_iterator i("/sys/class/thermal",ec),end; !ec && i!=end; i.increment(ec))
        if(i->path().filename().string().rfind(prefix,0)==0) out.push_back(i->path());
    std::sort(out.begin(),out.end());
    return out;
}
t::TemperatureType sensorType(const std::string& n) {
    if(n.rfind("cpu",0)==0) return t::TemperatureType::CPU;
    if(n.rfind("gpu",0)==0) return t::TemperatureType::GPU;
    if(n=="battery" || n=="battery-thermal") return t::TemperatureType::BATTERY;
    if(n=="skin" || n=="skin-thermal") return t::TemperatureType::SKIN;
    return t::TemperatureType::UNKNOWN;
}
struct Zone {
    fs::path path;
    std::string name;
    t::TemperatureType type;
    float passive=NAN, hot=NAN, critical=NAN;
};
void minimum(float& a,float b) { if(std::isnan(a)||b<a) a=b; }
std::vector<Zone> discover() {
    std::vector<Zone> result;
    for(const auto& p:nodes("thermal_zone")) {
        auto n=read(p/"type");
        if(n.empty()) continue;
        Zone z{p,n+"@"+p.filename().string(),sensorType(n)};
        if(z.type==t::TemperatureType::UNKNOWN) continue;
        for(int i=0;i<64;i++) {
            auto b=p/("trip_point_"+std::to_string(i));
            auto v=number(b.string()+"_temp");
            auto kind=read(b.string()+"_type");
            if(!v) continue;
            float c=*v/1000.f;
            if(kind=="passive") minimum(z.passive,c);
            if(kind=="hot") minimum(z.hot,c);
            if(kind=="critical") minimum(z.critical,c);
        }
        result.push_back(z);
    }
    return result;
}
t::ThrottlingSeverity severity(const Zone& z,float c) {
    // Conservative reporting of observed kernel trip crossings, NOT a new
    // mitigation controller. Kernel remains responsible for cooling/shutdown.
    if(!std::isnan(z.critical)&&c>=z.critical) return t::ThrottlingSeverity::SHUTDOWN;
    if(!std::isnan(z.hot)&&c>=z.hot) return t::ThrottlingSeverity::CRITICAL;
    if(!std::isnan(z.passive)&&c>=z.passive) return t::ThrottlingSeverity::MODERATE;
    return t::ThrottlingSeverity::NONE;
}
template<class C,class T> struct Subscription {
    std::shared_ptr<C> cb;
    std::optional<T> type;
};
class Thermal final : public t::BnThermal {
    std::mutex lock;
    std::vector<Zone> zones;
    std::vector<Subscription<t::IThermalChangedCallback,t::TemperatureType>> callbacks;
    std::vector<Subscription<t::ICoolingDeviceChangedCallback,t::CoolingType>> coolingCallbacks;
    std::map<std::string,t::ThrottlingSeverity> last;
    std::map<std::string,int64_t> lastCooling;
    std::vector<Zone> snapshot() {
        std::lock_guard<std::mutex> g(lock);
        if(zones.empty()) zones=discover();
        return zones;
    }
    ScopedAStatus temperatures(std::optional<t::TemperatureType> type,std::vector<t::Temperature>* out) {
        out->clear();
        for(const auto& z:snapshot()) {
            if(type && z.type!=*type) continue;
            auto v=number(z.path/"temp");
            t::Temperature x;
            x.name=z.name; x.type=z.type;
            x.value=v?*v/1000.f:NAN;
            x.throttlingStatus=v?severity(z,x.value):t::ThrottlingSeverity::NONE;
            out->push_back(x);
        }
        return ScopedAStatus::ok();
    }
    ScopedAStatus thresholds(std::optional<t::TemperatureType> type,std::vector<t::TemperatureThreshold>* out) {
        out->clear();
        for(const auto& z:snapshot()) {
            if(type && z.type!=*type) continue;
            t::TemperatureThreshold x;
            x.name=z.name; x.type=z.type;
            x.hotThrottlingThresholds.assign(7,NAN);
            x.coldThrottlingThresholds.assign(7,NAN);
            x.hotThrottlingThresholds[2]=z.passive;
            x.hotThrottlingThresholds[4]=z.hot;
            x.hotThrottlingThresholds[6]=z.critical;
            out->push_back(x);
        }
        return ScopedAStatus::ok();
    }
    ScopedAStatus cooling(std::optional<t::CoolingType> type,std::vector<t::CoolingDevice>* out) {
        out->clear();
        for(const auto& p:nodes("cooling_device")) {
            auto n=read(p/"type");
            if(n.find("cpufreq")==std::string::npos) continue;
            auto v=number(p/"cur_state");
            if(!v || (type && *type!=t::CoolingType::CPU)) continue;
            t::CoolingDevice x;
            x.name=n+"@"+p.filename().string(); x.type=t::CoolingType::CPU; x.value=*v;
            out->push_back(x);
        }
        return ScopedAStatus::ok();
    }
    template<class C,class T> ScopedAStatus add(std::vector<Subscription<C,T>>& list,const std::shared_ptr<C>& cb,std::optional<T> type) {
        if(!cb) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        std::lock_guard<std::mutex> g(lock);
        for(auto& e:list) if(e.cb->asBinder()==cb->asBinder()) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        list.push_back({cb,type});
        return ScopedAStatus::ok();
    }
    template<class C,class T> ScopedAStatus remove(std::vector<Subscription<C,T>>& list,const std::shared_ptr<C>& cb) {
        if(!cb) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        std::lock_guard<std::mutex> g(lock);
        auto i=std::find_if(list.begin(),list.end(),[&](auto& e){return e.cb->asBinder()==cb->asBinder();});
        if(i==list.end()) return ScopedAStatus::fromExceptionCode(EX_ILLEGAL_ARGUMENT);
        list.erase(i);
        return ScopedAStatus::ok();
    }
public:
    ScopedAStatus getTemperatures(std::vector<t::Temperature>* o) override {return temperatures({},o);}
    ScopedAStatus getTemperaturesWithType(t::TemperatureType x,std::vector<t::Temperature>* o) override {return temperatures(x,o);}
    ScopedAStatus getTemperatureThresholds(std::vector<t::TemperatureThreshold>* o) override {return thresholds({},o);}
    ScopedAStatus getTemperatureThresholdsWithType(t::TemperatureType x,std::vector<t::TemperatureThreshold>* o) override {return thresholds(x,o);}
    ScopedAStatus getCoolingDevices(std::vector<t::CoolingDevice>* o) override {return cooling({},o);}
    ScopedAStatus getCoolingDevicesWithType(t::CoolingType x,std::vector<t::CoolingDevice>* o) override {return cooling(x,o);}
    ScopedAStatus registerThermalChangedCallback(const std::shared_ptr<t::IThermalChangedCallback>& c) override {return add(callbacks,c,std::optional<t::TemperatureType>{});}
    ScopedAStatus registerThermalChangedCallbackWithType(const std::shared_ptr<t::IThermalChangedCallback>& c,t::TemperatureType x) override {return add(callbacks,c,std::optional<t::TemperatureType>{x});}
    ScopedAStatus unregisterThermalChangedCallback(const std::shared_ptr<t::IThermalChangedCallback>& c) override {return remove(callbacks,c);}
    ScopedAStatus registerCoolingDeviceChangedCallbackWithType(const std::shared_ptr<t::ICoolingDeviceChangedCallback>& c,t::CoolingType x) override {return add(coolingCallbacks,c,std::optional<t::CoolingType>{x});}
    ScopedAStatus unregisterCoolingDeviceChangedCallback(const std::shared_ptr<t::ICoolingDeviceChangedCallback>& c) override {return remove(coolingCallbacks,c);}
    void poll() {
        for(;;) {
            std::vector<t::Temperature> temps; temperatures({},&temps);
            std::vector<t::CoolingDevice> cool; cooling({},&cool);
            decltype(callbacks) tc; decltype(coolingCallbacks) cc;
            {std::lock_guard<std::mutex> g(lock); tc=callbacks; cc=coolingCallbacks;}
            for(const auto& x:temps) {
                if(std::isnan(x.value)) continue;
                auto i=last.find(x.name);
                if(i!=last.end()&&i->second==x.throttlingStatus) continue;
                last[x.name]=x.throttlingStatus;
                for(auto& e:tc) if(!e.type||*e.type==x.type) {
                    auto status=e.cb->notifyThrottling(x);
                    if(!status.isOk()) remove(callbacks,e.cb);
                }
            }
            for(const auto& x:cool) {
                auto i=lastCooling.find(x.name);
                if(i!=lastCooling.end()&&i->second==x.value) continue;
                lastCooling[x.name]=x.value;
                for(auto& e:cc) if(!e.type||*e.type==x.type) {
                    auto status=e.cb->notifyCoolingDeviceChanged(x);
                    if(!status.isOk()) remove(coolingCallbacks,e.cb);
                }
            }
            std::this_thread::sleep_for(2s);
        }
    }
};
}
int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(4);
    auto service=ndk::SharedRefBase::make<Thermal>();
    std::string instance=std::string(t::IThermal::descriptor)+"/default";
    if(AServiceManager_addService(service->asBinder().get(),instance.c_str())!=STATUS_OK) return 1;
    std::thread([service]{service->poll();}).detach();
    ABinderProcess_joinThreadPool();
    return 1;
}
