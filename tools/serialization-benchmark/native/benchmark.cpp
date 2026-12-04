#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <numeric>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include <google/protobuf/struct.pb.h>
#include <google/protobuf/util/message_differencer.h>
#include <google/protobuf/util/json_util.h>
#include <flatbuffers/flatbuffers.h>
#include <flatbuffers/flexbuffers.h>
#include "benchmark.pb.h"
#include "static_generated.h"

using Clock = std::chrono::steady_clock;
namespace proto = swag::serialization::benchmark;
namespace fb = Swag::Serialization::Benchmark;
static volatile uint64_t readSink = 0;

static std::string readFile(const char* path) {
  std::ifstream in(path, std::ios::binary);
  if (!in) throw std::runtime_error(std::string("cannot open ") + path);
  return std::string(std::istreambuf_iterator<char>(in), {});
}
static std::string bytesFromBase64(const std::string& s) {
  static const std::string chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  std::string out; int val = 0, bits = -8;
  for (unsigned char c : s) { if (c == '=') break; auto p = chars.find(c); if (p == std::string::npos) throw std::runtime_error("invalid base64"); val = (val << 6) | int(p); bits += 6; if (bits >= 0) { out.push_back(char((val >> bits) & 255)); bits -= 8; } }
  return out;
}
static std::string markerBytes(const google::protobuf::Value& v) {
  if (v.kind_case() != google::protobuf::Value::kStructValue || v.struct_value().fields_size() != 1 || !v.struct_value().fields().contains("$bytes")) throw std::runtime_error("expected $bytes marker");
  return bytesFromBase64(v.struct_value().fields().at("$bytes").string_value());
}
static google::protobuf::Struct parseStruct(const std::string& json) {
  google::protobuf::Struct s;
  auto st = google::protobuf::util::JsonStringToMessage(json, &s);
  if (!st.ok()) throw std::runtime_error(st.ToString());
  return s;
}
static void fillStatic(const google::protobuf::Struct& src, proto::StaticCorpus* dst) {
  for (const auto& rv : src.fields().at("rows").list_value().values()) {
    const auto& m = rv.struct_value().fields(); auto* r = dst->add_rows();
    r->set_id((int64_t)m.at("id").number_value()); r->set_name(m.at("name").string_value()); r->set_active(m.at("active").bool_value());
    for (const auto& x : m.at("scores").list_value().values()) r->add_scores((int32_t)x.number_value());
    std::string p; for (const auto& x : m.at("payload").list_value().values()) p.push_back(char((int)x.number_value())); r->set_payload(p);
  }
}
static void fillRich(const google::protobuf::Struct& src, proto::Corpus* dst) {
  dst->set_format(src.fields().at("format").string_value());
  dst->set_version(static_cast<uint64_t>(src.fields().at("version").number_value()));
  for (const auto& rv : src.fields().at("rows").list_value().values()) {
    const auto& m = rv.struct_value().fields(); auto* r = dst->add_rows();
    r->set_id((int64_t)m.at("id").number_value()); r->set_name(m.at("name").string_value()); r->set_active(m.at("active").bool_value());
    for (const auto& x : m.at("scores").list_value().values()) r->add_scores((int32_t)x.number_value());
    for (const auto& [k,v] : m.at("attrs").struct_value().fields()) (*r->mutable_attrs())[k] = v.string_value();
    r->set_payload(markerBytes(m.at("payload")));
    r->mutable_unknown()->CopyFrom(m.at("unknown").struct_value());
  }
}
static void flexValue(flexbuffers::Builder& b, const google::protobuf::Value& v) {
  using namespace google::protobuf;
  switch (v.kind_case()) {
    case Value::kNullValue: b.Null(); break;
    case Value::kNumberValue: {
      const double n=v.number_value();
      if(std::isfinite(n)&&std::trunc(n)==n&&n>=-std::ldexp(1.0,63)&&n<std::ldexp(1.0,63)) b.Int(static_cast<int64_t>(n));
      else b.Double(n);
      break;
    }
    case Value::kStringValue: b.String(v.string_value()); break;
    case Value::kBoolValue: b.Bool(v.bool_value()); break;
    case Value::kListValue: { auto s=b.StartVector(); for (const auto& x:v.list_value().values()) flexValue(b,x); b.EndVector(s,false,false); break; }
    case Value::kStructValue: {
      const auto& fields=v.struct_value().fields();
      if (fields.size()==1 && fields.contains("$bytes")) { auto data=bytesFromBase64(fields.at("$bytes").string_value()); b.Blob(data.data(), data.size()); break; }
      auto s=b.StartMap(); std::vector<std::pair<std::string,const Value*>> ordered; ordered.reserve(fields.size());
      for (const auto& [k,x]:fields) ordered.emplace_back(k,&x);
      std::sort(ordered.begin(),ordered.end(),[](const auto& a,const auto& c){return a.first<c.first;});
      for (const auto& [k,x]:ordered) { b.Key(k); flexValue(b,*x); } b.EndMap(s); break;
    }
    default: throw std::runtime_error("unsupported protobuf JSON value");
  }
}
static bool flexMatches(const google::protobuf::Value& v, const flexbuffers::Reference& r) {
  using namespace google::protobuf;
  switch (v.kind_case()) {
    case Value::kNullValue: return r.IsNull();
    case Value::kBoolValue: return r.IsBool() && r.AsBool()==v.bool_value();
    case Value::kNumberValue: return r.IsNumeric() && r.AsDouble()==v.number_value();
    case Value::kStringValue: return r.IsString() && r.AsString().str()==v.string_value();
    case Value::kListValue: {
      if (!r.IsVector() || r.AsVector().size()!=size_t(v.list_value().values_size())) return false;
      auto x=r.AsVector(); for(size_t i=0;i<x.size();i++) if(!flexMatches(v.list_value().values((int)i),x[i])) return false; return true;
    }
    case Value::kStructValue: {
      const auto& fields=v.struct_value().fields();
      if(fields.size()==1 && fields.contains("$bytes")) { auto bytes=bytesFromBase64(fields.at("$bytes").string_value()); if(!r.IsBlob())return false; auto b=r.AsBlob(); return b.size()==bytes.size() && std::equal(bytes.begin(),bytes.end(),reinterpret_cast<const char*>(b.data())); }
      if(!r.IsMap() || r.AsMap().size()!=fields.size())return false;
      auto map=r.AsMap(); for(const auto&[k,x]:fields)if(!flexMatches(x,map[k]))return false; return true;
    }
    default: return false;
  }
}
static uint64_t flexWalk(const flexbuffers::Reference& r) {
  if (r.IsNull()) return 1;
  if (r.IsBool()) return r.AsBool() ? 3 : 2;
  if (r.IsInt()) return static_cast<uint64_t>(r.AsInt64());
  if (r.IsUInt()) return r.AsUInt64();
  if (r.IsFloat()) return static_cast<uint64_t>(r.AsDouble() * 1000003.0);
  if (r.IsString()) { auto s=r.AsString(); uint64_t h=s.size(); for(size_t i=0;i<s.size();++i)h=h*33+static_cast<unsigned char>(s.c_str()[i]); return h; }
  if (r.IsBlob()) { auto b=r.AsBlob(); uint64_t h=b.size(); for(size_t i=0;i<b.size();++i)h=h*33+b.data()[i]; return h; }
  uint64_t h=0;
  if (r.IsMap()) { auto m=r.AsMap(); auto keys=m.Keys(); auto vals=m.Values(); for(size_t i=0;i<keys.size();++i){const char*k=keys[i].AsKey();while(*k)h=h*33+static_cast<unsigned char>(*k++);h^=flexWalk(vals[i]);} return h; }
  if (r.IsVector() || r.IsTypedVector() || r.IsFixedTypedVector()) { auto v=r.AsVector(); for(size_t i=0;i<v.size();++i)h=h*33+flexWalk(v[i]); return h; }
  return 0;
}
class StaticCorpusHasher {
 public:
  void beginRows(size_t count) { mixU64(count); }
  void beginRow(int64_t id, std::string_view name, bool active, size_t scoreCount) {
    mixU64(static_cast<uint64_t>(id));
    mixString(name);
    mixByte(active ? 1 : 0);
    mixU64(scoreCount);
  }
  void addScore(int32_t score) {
    mixU64(static_cast<uint64_t>(static_cast<int64_t>(score)));
  }
  void addPayload(std::string_view payload) { mixString(payload); }
  uint64_t finish() const { return hash_; }

 private:
  void mixByte(uint8_t value) { hash_ = (hash_ ^ value) * 1099511628211ULL; }
  void mixU64(uint64_t value) {
    for (unsigned i = 0; i < 8; ++i) mixByte(static_cast<uint8_t>(value >> (i * 8)));
  }
  void mixString(std::string_view value) {
    mixU64(value.size());
    for (unsigned char c : value) mixByte(c);
  }
  uint64_t hash_ = 1469598103934665603ULL;
};
static uint64_t hashStaticCorpus(const proto::StaticCorpus& corpus) {
  StaticCorpusHasher hash;
  hash.beginRows(corpus.rows_size());
  for (const auto& row : corpus.rows()) {
    hash.beginRow(row.id(), row.name(), row.active(), row.scores_size());
    for (int32_t score : row.scores()) hash.addScore(score);
    hash.addPayload(row.payload());
  }
  return hash.finish();
}
static double median(std::vector<double> x) { std::sort(x.begin(),x.end()); return x[x.size()/2]; }
template<class Encode, class Decode, class Verify>
static void measure(const std::string& label, Encode enc, Decode dec, Verify verify, int rounds, int iterations, bool measureEncode = true) {
  auto wire=enc(); verify(wire); std::vector<double> e,d;
  for(int r=0;r<rounds;r++) {
    if(measureEncode) {
      auto a=Clock::now(); for(int i=0;i<iterations;i++) { auto w=enc(); (void)w; } auto z=Clock::now();
      e.push_back(std::chrono::duration<double,std::micro>(z-a).count()/iterations);
    }
    auto b=Clock::now(); for(int i=0;i<iterations;i++) dec(wire); auto c=Clock::now();
    d.push_back(std::chrono::duration<double,std::micro>(c-b).count()/iterations);
  }
  std::cout<<label<<" bytes="<<wire.size()<<" encode_us="<<(measureEncode?std::to_string(median(e)):"shared")<<" decode_us="<<median(d)<<"\n";
}
int main(int argc,char**argv) try {
  if(argc<3) throw std::runtime_error("usage: benchmark static.json rich.json [rounds] [iterations]");
  const int rounds=argc>3?std::stoi(argv[3]):7, iterations=argc>4?std::stoi(argv[4]):80;
  auto sdoc=parseStruct(readFile(argv[1])); auto rdoc=parseStruct(readFile(argv[2]));
  proto::StaticCorpus stat; fillStatic(sdoc,&stat); proto::Corpus rich; fillRich(rdoc,&rich);
  auto protoStaticEncode=[&]{std::string w; if(!stat.SerializeToString(&w)) abort(); return w;};
  auto protoStaticVerify=[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())||!google::protobuf::util::MessageDifferencer::Equals(x,stat)) abort();};
  measure("protobuf-static-parse-only",protoStaticEncode,[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())) abort();},protoStaticVerify,rounds,iterations);
  const uint64_t expectedStaticHash=hashStaticCorpus(stat);
  measure("protobuf-static-parse-walk",protoStaticEncode,[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())) abort(); const auto hash=hashStaticCorpus(x); if(hash!=expectedStaticHash) abort(); readSink=readSink^hash;},protoStaticVerify,rounds,iterations,false);
  measure("protobuf-rich",[&]{std::string w; if(!rich.SerializeToString(&w)) abort(); return w;},[&](const std::string&w){proto::Corpus x; if(!x.ParseFromArray(w.data(),w.size())) abort();},[&](const std::string&w){proto::Corpus x; if(!x.ParseFromArray(w.data(),w.size())||!google::protobuf::util::MessageDifferencer::Equals(x,rich)) abort();},rounds,iterations);

  auto flatEncode=[&]{ flatbuffers::FlatBufferBuilder b(1024); std::vector<flatbuffers::Offset<fb::StaticRow>> rows; rows.reserve(stat.rows_size());
    for(const auto&r:stat.rows()){ auto n=b.CreateString(r.name()); auto sc=b.CreateVector(r.scores().data(),r.scores_size()); auto p=b.CreateVector((const uint8_t*)r.payload().data(),r.payload().size()); rows.push_back(fb::CreateStaticRow(b,r.id(),n,r.active(),sc,p)); }
    auto rv=b.CreateVector(rows); auto root=fb::CreateStaticCorpus(b,rv); fb::FinishStaticCorpusBuffer(b,root); return std::vector<uint8_t>(b.GetBufferPointer(),b.GetBufferPointer()+b.GetSize()); };
  auto flatVerify=[&](const std::vector<uint8_t>&w,bool unpack){ flatbuffers::Verifier v(w.data(),w.size()); if(!fb::VerifyStaticCorpusBuffer(v)) abort(); auto*root=fb::GetStaticCorpus(w.data()); if(root->rows()->size()!=size_t(stat.rows_size())) abort();
    if(!unpack)for(size_t i=0;i<root->rows()->size();++i){auto*x=root->rows()->Get(i); const auto&y=stat.rows((int)i); if(x->id()!=y.id()||x->name()->str()!=y.name()||x->active()!=y.active()||x->scores()->size()!=size_t(y.scores_size())||x->payload()->size()!=y.payload().size()) abort(); for(size_t j=0;j<x->scores()->size();j++)if(x->scores()->Get(j)!=y.scores((int)j))abort(); for(size_t j=0;j<x->payload()->size();j++)if(x->payload()->Get(j)!=(uint8_t)y.payload()[j])abort(); }
    if(unpack){
      std::unique_ptr<fb::StaticCorpusT> o(root->UnPack()); if(o->rows.size()!=size_t(stat.rows_size()))abort();
      for(size_t i=0;i<o->rows.size();++i){const auto&x=*o->rows[i];const auto&y=stat.rows((int)i);if(x.id!=y.id()||x.name!=y.name()||x.active!=y.active()||x.scores.size()!=size_t(y.scores_size())||x.payload.size()!=y.payload().size())abort();for(size_t j=0;j<x.scores.size();++j)if(x.scores[j]!=y.scores((int)j))abort();for(size_t j=0;j<x.payload.size();++j)if(x.payload[j]!=(uint8_t)y.payload()[j])abort();}
    }
  };
  auto flatVerifyBuffer=[&](const std::vector<uint8_t>&w){flatbuffers::Verifier v(w.data(),w.size());if(!fb::VerifyStaticCorpusBuffer(v))abort();};
  auto flatDirectRead=[&](const std::vector<uint8_t>&w){auto*r=fb::GetStaticCorpus(w.data());StaticCorpusHasher hash;hash.beginRows(r->rows()->size());for(size_t i=0;i<r->rows()->size();++i){auto*x=r->rows()->Get(i);hash.beginRow(x->id(),x->name()->string_view(),x->active(),x->scores()->size());for(size_t j=0;j<x->scores()->size();++j)hash.addScore(x->scores()->Get(j));hash.addPayload(std::string_view(reinterpret_cast<const char*>(x->payload()->data()),x->payload()->size()));}const auto value=hash.finish();if(value!=expectedStaticHash)abort();readSink=readSink^value;};
  auto flatUnpackRead=[&](const std::vector<uint8_t>&w){auto*r=fb::GetStaticCorpus(w.data());std::unique_ptr<fb::StaticCorpusT> o(r->UnPack());StaticCorpusHasher hash;hash.beginRows(o->rows.size());for(const auto&x:o->rows){hash.beginRow(x->id,x->name,x->active,x->scores.size());for(auto v:x->scores)hash.addScore(v);hash.addPayload(std::string_view(reinterpret_cast<const char*>(x->payload.data()),x->payload.size()));}const auto value=hash.finish();if(value!=expectedStaticHash)abort();readSink=readSink^value;};
  auto flatVerifiedDirectRead=[&](const std::vector<uint8_t>&w){flatVerifyBuffer(w);flatDirectRead(w);};
  auto flatVerifiedUnpackRead=[&](const std::vector<uint8_t>&w){flatVerifyBuffer(w);flatUnpackRead(w);};
  auto flatVerifiedUnpackOnlyRead=[&](const std::vector<uint8_t>&w){flatVerifyBuffer(w);auto*r=fb::GetStaticCorpus(w.data());std::unique_ptr<fb::StaticCorpusT> o(r->UnPack());if(o->rows.size()!=size_t(stat.rows_size()))abort();readSink=readSink^o->rows.size();};
  auto fw=flatEncode(); flatVerify(fw,false); measure("flatbuffers-static-trusted-direct",flatEncode,flatDirectRead,[&](const auto&w){flatVerify(w,false);},rounds,iterations);
  measure("flatbuffers-static-trusted-unpack",flatEncode,flatUnpackRead,[&](const auto&w){flatVerify(w,true);},rounds,iterations,false);
  measure("flatbuffers-static-verified-direct",flatEncode,flatVerifiedDirectRead,[&](const auto&w){flatVerify(w,false);},rounds,iterations,false);
  measure("flatbuffers-static-verified-unpack",flatEncode,flatVerifiedUnpackRead,[&](const auto&w){flatVerify(w,true);},rounds,iterations,false);
  measure("flatbuffers-static-verified-unpack-only",flatEncode,flatVerifiedUnpackOnlyRead,[&](const auto&w){flatVerify(w,true);},rounds,iterations,false);

  google::protobuf::Value richValue; richValue.mutable_struct_value()->CopyFrom(rdoc);
  auto flexEncode=[&]{ flexbuffers::Builder b; flexValue(b,richValue); b.Finish(); return b.GetBuffer(); };
  auto flexVerify=[&](const std::vector<uint8_t>&w){ auto root=flexbuffers::GetRoot(w); if(!flexMatches(richValue,root))abort(); };
  measure("flexbuffers-rich-direct",flexEncode,[&](const auto&w){auto root=flexbuffers::GetRoot(w);readSink=readSink^flexWalk(root);},flexVerify,rounds,iterations);
  return 0;
} catch(const std::exception&e){std::cerr<<"error: "<<e.what()<<"\n";return 2;}
