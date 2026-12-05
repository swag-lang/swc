#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fstream>
#include <iostream>
#include <iterator>
#include <limits>
#include <numeric>
#include <string>
#include <string_view>
#include <utility>
#include <vector>
#if defined(__x86_64__) || defined(__i386__)
#include <nmmintrin.h>
#endif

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

// Match TagBin2's 48-byte document envelope while leaving the body in its native format.
// The fixed type ID identifies the static corpus; record/field types remain represented by
// each competitor's generated schema in this static, homogeneous profile.
static constexpr uint8_t externalMagic[8] = {'S','W','A','G','E','X','2','\0'};
static std::array<uint8_t,16> staticTypeId = {
  0xe7,0x5d,0x4d,0x11,0x2a,0x54,0x4b,0x6f,0x8e,0x10,0xf1,0xa8,0xb7,0xce,0x0d,0x31
};
static std::array<uint8_t,16> staticRowTypeId = {
  0x09,0x5e,0xef,0x32,0x48,0xa1,0x4d,0x7e,0x9d,0xc1,0xae,0x8f,0x64,0x4f,0xc2,0x09
};
static uint32_t staticSchemaVersion = 1;
static uint32_t staticRowSchemaVersion = 1;
static constexpr size_t externalHeaderSize = 48;

static uint32_t crc32c(const uint8_t* data, size_t size) {
#if (defined(__x86_64__) || defined(__i386__)) && defined(__SSE4_2__)
  if (__builtin_cpu_supports("sse4.2")) {
    uint64_t crc = 0xffffffffu;
    while (size >= sizeof(uint64_t)) {
      uint64_t word;
      std::memcpy(&word, data, sizeof(word));
      crc = _mm_crc32_u64(crc, word);
      data += sizeof(word);
      size -= sizeof(word);
    }
    uint32_t tail = static_cast<uint32_t>(crc);
    while (size--) tail = _mm_crc32_u8(tail, *data++);
    return ~tail;
  }
#endif
  uint32_t crc = 0xffffffffu;
  for (size_t i = 0; i < size; ++i) {
    crc ^= data[i];
    for (unsigned bit = 0; bit < 8; ++bit)
      crc = (crc >> 1) ^ ((crc & 1) ? 0x82f63b78u : 0u);
  }
  return ~crc;
}
static void writeLE(std::vector<uint8_t>& out, size_t offset, uint64_t value, size_t width) {
  for (size_t i = 0; i < width; ++i) out[offset + i] = static_cast<uint8_t>(value >> (i * 8));
}
static uint64_t readLE(const uint8_t* data, size_t width) {
  uint64_t value = 0;
  for (size_t i = 0; i < width; ++i) value |= uint64_t(data[i]) << (i * 8);
  return value;
}
struct PayloadView { const uint8_t* data; size_t size; };
static std::vector<uint8_t> wrapExternal(const uint8_t* payload, size_t size) {
  std::vector<uint8_t> out(externalHeaderSize + size);
  std::copy(std::begin(externalMagic), std::end(externalMagic), out.begin());
  writeLE(out, 8, 2, 2);   // envelope major
  writeLE(out, 10, 0, 2);  // envelope minor
  writeLE(out, 12, 0, 4);  // reserved flags
  std::copy(staticTypeId.begin(), staticTypeId.end(), out.begin() + 16);
  writeLE(out, 32, staticSchemaVersion, 4);
  writeLE(out, 36, size, 8);
  if (size) std::copy(payload, payload + size, out.begin() + externalHeaderSize);
  writeLE(out, 44, crc32c(out.data() + externalHeaderSize, size), 4);
  return out;
}
static std::vector<uint8_t> wrapExternal(const std::string& payload) {
  return wrapExternal(reinterpret_cast<const uint8_t*>(payload.data()), payload.size());
}
static std::vector<uint8_t> wrapExternal(const std::vector<uint8_t>& payload) {
  return wrapExternal(payload.data(), payload.size());
}
static PayloadView unwrapExternal(const std::vector<uint8_t>& document) {
  if (document.size() < externalHeaderSize ||
      !std::equal(std::begin(externalMagic), std::end(externalMagic), document.begin()) ||
      readLE(document.data() + 8, 2) != 2 || readLE(document.data() + 10, 2) != 0 ||
      readLE(document.data() + 12, 4) != 0 ||
      !std::equal(staticTypeId.begin(), staticTypeId.end(), document.begin() + 16) ||
      readLE(document.data() + 32, 4) != staticSchemaVersion ||
      readLE(document.data() + 36, 8) != document.size() - externalHeaderSize)
    throw std::runtime_error("invalid external benchmark envelope");
  const auto* payload = document.data() + externalHeaderSize;
  const size_t size = document.size() - externalHeaderSize;
  if (readLE(document.data() + 44, 4) != crc32c(payload, size))
    throw std::runtime_error("external benchmark envelope CRC-32C mismatch");
  return {payload, size};
}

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
static std::array<uint8_t,16> parseUuid(std::string_view text) {
  std::array<uint8_t,16> result{};
  size_t byte = 0;
  int high = -1;
  for (char c : text) {
    if (c == '-') continue;
    int value = c >= '0' && c <= '9' ? c - '0' :
                c >= 'a' && c <= 'f' ? c - 'a' + 10 :
                c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
    if (value < 0) throw std::runtime_error("invalid UUID in static.schema.json");
    if (high < 0) high = value;
    else {
      if (byte >= result.size()) throw std::runtime_error("UUID is too long in static.schema.json");
      result[byte++] = static_cast<uint8_t>((high << 4) | value);
      high = -1;
    }
  }
  if (byte != result.size() || high >= 0)
    throw std::runtime_error("UUID must contain exactly 16 bytes in static.schema.json");
  return result;
}
static uint32_t schemaVersion(const google::protobuf::Value& value) {
  const double number = value.number_value();
  if (!std::isfinite(number) || std::trunc(number) != number || number < 0 ||
      number > std::numeric_limits<uint32_t>::max())
    throw std::runtime_error("schema version must be an unsigned 32-bit integer");
  return static_cast<uint32_t>(number);
}
static void loadStaticSchema(const std::string& path) {
  const auto schema = parseStruct(readFile(path.c_str()));
  const auto& root = schema.fields().at("root").struct_value().fields();
  const auto& row = schema.fields().at("row").struct_value().fields();
  staticTypeId = parseUuid(root.at("type_id").string_value());
  staticSchemaVersion = schemaVersion(root.at("version"));
  staticRowTypeId = parseUuid(row.at("type_id").string_value());
  staticRowSchemaVersion = schemaVersion(row.at("version"));
}
static void fillStatic(const google::protobuf::Struct& src, proto::StaticCorpus* dst) {
  for (const auto& rv : src.fields().at("rows").list_value().values()) {
    const auto& m = rv.struct_value().fields(); auto* r = dst->add_rows();
    r->set_id((int64_t)m.at("id").number_value()); r->set_name(m.at("name").string_value()); r->set_active(m.at("active").bool_value());
    for (const auto& x : m.at("scores").list_value().values()) r->add_scores((int32_t)x.number_value());
    std::string p; for (const auto& x : m.at("payload").list_value().values()) p.push_back(char((int)x.number_value())); r->set_payload(p);
  }
}
static proto::TaggedStaticCorpus fillTaggedStatic(const proto::StaticCorpus& src) {
  proto::TaggedStaticCorpus dst;
  for (const auto& source : src.rows()) {
    auto* row = dst.add_rows();
    row->set_type_id(reinterpret_cast<const char*>(staticRowTypeId.data()), staticRowTypeId.size());
    row->set_version(staticRowSchemaVersion);
    row->set_id(source.id());
    row->set_name(source.name());
    row->set_active(source.active());
    for (int32_t score : source.scores()) row->add_scores(score);
    row->set_payload(source.payload());
  }
  return dst;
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
  void addTypeId(std::string_view typeId) { mixString(typeId); }
  void addSchemaVersion(uint32_t version) { mixU64(version); }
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
static uint64_t hashTaggedStaticCorpus(const proto::TaggedStaticCorpus& corpus) {
  StaticCorpusHasher hash;
  hash.beginRows(corpus.rows_size());
  for (const auto& row : corpus.rows()) {
    hash.addTypeId(row.type_id());
    hash.addSchemaVersion(row.version());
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
  if(argc<3) throw std::runtime_error("usage: benchmark static.json rich.json [rounds] [iterations] [static.schema.json]");
  static constexpr uint8_t crcTest[] = {'1','2','3','4','5','6','7','8','9'};
  if (crc32c(crcTest, sizeof(crcTest)) != 0xe3069283u)
    throw std::runtime_error("CRC-32C implementation failed its known-vector check");
  const int rounds=argc>3?std::stoi(argv[3]):7, iterations=argc>4?std::stoi(argv[4]):80;
  if (argc > 5) loadStaticSchema(argv[5]);
  auto sdoc=parseStruct(readFile(argv[1])); auto rdoc=parseStruct(readFile(argv[2]));
  proto::StaticCorpus stat; fillStatic(sdoc,&stat); auto taggedStat=fillTaggedStatic(stat); proto::Corpus rich; fillRich(rdoc,&rich);
  auto protoStaticEncode=[&]{std::string w; if(!stat.SerializeToString(&w)) abort(); return w;};
  auto protoStaticVerify=[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())||!google::protobuf::util::MessageDifferencer::Equals(x,stat)) abort();};
  measure("protobuf-static-parse-only",protoStaticEncode,[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())) abort();},protoStaticVerify,rounds,iterations);
  const uint64_t expectedStaticHash=hashStaticCorpus(stat);
  measure("protobuf-static-parse-walk",protoStaticEncode,[&](const std::string&w){proto::StaticCorpus x; if(!x.ParseFromArray(w.data(),w.size())) abort(); const auto hash=hashStaticCorpus(x); if(hash!=expectedStaticHash) abort(); readSink=readSink^hash;},protoStaticVerify,rounds,iterations,false);
  auto protoStaticEnvelopeEncode=[&]{return wrapExternal(protoStaticEncode());};
  auto protoStaticEnvelopeVerify=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::StaticCorpus x;if(!x.ParseFromArray(p.data,p.size)||!google::protobuf::util::MessageDifferencer::Equals(x,stat))abort();};
  measure("protobuf-static-envelope",protoStaticEnvelopeEncode,[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::StaticCorpus x;if(!x.ParseFromArray(p.data,p.size))abort();},protoStaticEnvelopeVerify,rounds,iterations);
  auto protoStaticEnvelopeWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::StaticCorpus x;if(!x.ParseFromArray(p.data,p.size))abort();const auto hash=hashStaticCorpus(x);if(hash!=expectedStaticHash)abort();readSink=readSink^hash;};
  measure("protobuf-static-envelope-parse-walk",protoStaticEnvelopeEncode,protoStaticEnvelopeWalk,protoStaticEnvelopeVerify,rounds,iterations,false);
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
  auto flatEnvelopeEncode=[&]{return wrapExternal(flatEncode());};
  auto flatEnvelopeVerify=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);std::vector<uint8_t> payload(p.data,p.data+p.size);flatVerify(payload,true);};
  auto flatEnvelopeUnpackRead=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!fb::VerifyStaticCorpusBuffer(v))abort();auto*r=fb::GetStaticCorpus(p.data);std::unique_ptr<fb::StaticCorpusT> o(r->UnPack());if(o->rows.size()!=size_t(stat.rows_size()))abort();readSink=readSink^o->rows.size();};
  auto flatEnvelopeUnpackWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!fb::VerifyStaticCorpusBuffer(v))abort();auto*r=fb::GetStaticCorpus(p.data);std::unique_ptr<fb::StaticCorpusT> o(r->UnPack());StaticCorpusHasher hash;hash.beginRows(o->rows.size());for(const auto&x:o->rows){hash.beginRow(x->id,x->name,x->active,x->scores.size());for(auto value:x->scores)hash.addScore(value);hash.addPayload(std::string_view(reinterpret_cast<const char*>(x->payload.data()),x->payload.size()));}const auto value=hash.finish();if(value!=expectedStaticHash)abort();readSink=readSink^value;};
  auto flatEnvelopeDirectWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!fb::VerifyStaticCorpusBuffer(v))abort();auto*r=fb::GetStaticCorpus(p.data);StaticCorpusHasher hash;hash.beginRows(r->rows()->size());for(size_t i=0;i<r->rows()->size();++i){auto*x=r->rows()->Get(i);hash.beginRow(x->id(),x->name()->string_view(),x->active(),x->scores()->size());for(size_t j=0;j<x->scores()->size();++j)hash.addScore(x->scores()->Get(j));hash.addPayload(std::string_view(reinterpret_cast<const char*>(x->payload()->data()),x->payload()->size()));}const auto value=hash.finish();if(value!=expectedStaticHash)abort();readSink=readSink^value;};
  measure("flatbuffers-static-envelope-verified-unpack-only",flatEnvelopeEncode,flatEnvelopeUnpackRead,flatEnvelopeVerify,rounds,iterations);
  measure("flatbuffers-static-envelope-verified-unpack-walk",flatEnvelopeEncode,flatEnvelopeUnpackWalk,flatEnvelopeVerify,rounds,iterations,false);
  measure("flatbuffers-static-envelope-verified-direct-walk",flatEnvelopeEncode,flatEnvelopeDirectWalk,flatEnvelopeVerify,rounds,iterations,false);

  // Nested identity/version profile: the protobuf message is populated once before timing;
  // FlatBuffers builds its generated tables on each encode, as in the static profile above.
  auto taggedProtoEncode=[&]{std::string body;if(!taggedStat.SerializeToString(&body))abort();return wrapExternal(body);};
  const uint64_t expectedTaggedHash=hashTaggedStaticCorpus(taggedStat);
  auto taggedProtoVerify=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::TaggedStaticCorpus x;if(!x.ParseFromArray(p.data,p.size))throw std::runtime_error("nested-tag Protobuf payload did not parse");if(!google::protobuf::util::MessageDifferencer::Equals(x,taggedStat))throw std::runtime_error("nested-tag Protobuf round trip differs from its source");};
  auto taggedProtoParse=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::TaggedStaticCorpus x;if(!x.ParseFromArray(p.data,p.size)||x.rows_size()!=stat.rows_size())abort();for(const auto&row:x.rows())if(row.type_id().size()!=staticRowTypeId.size()||std::memcmp(row.type_id().data(),staticRowTypeId.data(),staticRowTypeId.size())!=0||row.version()!=staticRowSchemaVersion)abort();readSink=readSink^x.rows_size();};
  auto taggedProtoWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);proto::TaggedStaticCorpus x;if(!x.ParseFromArray(p.data,p.size))abort();const auto hash=hashTaggedStaticCorpus(x);if(hash!=expectedTaggedHash)abort();readSink=readSink^hash;};
  measure("protobuf-static-nested-tags-envelope",taggedProtoEncode,taggedProtoParse,taggedProtoVerify,rounds,iterations);
  measure("protobuf-static-nested-tags-envelope-parse-walk",taggedProtoEncode,taggedProtoWalk,taggedProtoVerify,rounds,iterations,false);

  auto flatTaggedEncode=[&]{flatbuffers::FlatBufferBuilder b(1024);std::vector<flatbuffers::Offset<fb::TaggedStaticRow>> rows;rows.reserve(stat.rows_size());for(const auto&source:stat.rows()){auto typeId=b.CreateVector(staticRowTypeId.data(),staticRowTypeId.size());auto name=b.CreateString(source.name());auto scores=b.CreateVector(source.scores().data(),source.scores_size());auto payload=b.CreateVector(reinterpret_cast<const uint8_t*>(source.payload().data()),source.payload().size());rows.push_back(fb::CreateTaggedStaticRow(b,typeId,staticRowSchemaVersion,source.id(),name,source.active(),scores,payload));}auto vector=b.CreateVector(rows);auto root=fb::CreateTaggedStaticCorpus(b,vector);b.Finish(root);return std::vector<uint8_t>(b.GetBufferPointer(),b.GetBufferPointer()+b.GetSize());};
  auto flatTaggedEnvelopeEncode=[&]{return wrapExternal(flatTaggedEncode());};
  auto requireFlatTaggedRow=[&](const fb::TaggedStaticRow*row){if(!row->type_id()||row->type_id()->size()!=staticRowTypeId.size()||!std::equal(row->type_id()->begin(),row->type_id()->end(),staticRowTypeId.begin())||row->version()!=staticRowSchemaVersion)abort();};
  auto flatTaggedVerify=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!v.VerifyBuffer<fb::TaggedStaticCorpus>(nullptr))abort();auto*root=flatbuffers::GetRoot<fb::TaggedStaticCorpus>(p.data);if(root->rows()->size()!=size_t(stat.rows_size()))abort();for(size_t i=0;i<root->rows()->size();++i){auto*x=root->rows()->Get(i);const auto&y=stat.rows((int)i);requireFlatTaggedRow(x);if(x->id()!=y.id()||x->name()->str()!=y.name()||x->active()!=y.active()||x->scores()->size()!=size_t(y.scores_size())||x->payload()->size()!=y.payload().size())abort();for(size_t j=0;j<x->scores()->size();++j)if(x->scores()->Get(j)!=y.scores((int)j))abort();for(size_t j=0;j<x->payload()->size();++j)if(x->payload()->Get(j)!=(uint8_t)y.payload()[j])abort();}std::unique_ptr<fb::TaggedStaticCorpusT> unpacked(root->UnPack());if(unpacked->rows.size()!=size_t(stat.rows_size()))abort();for(size_t i=0;i<unpacked->rows.size();++i){const auto&x=*unpacked->rows[i];const auto&y=stat.rows((int)i);if(x.type_id.size()!=staticRowTypeId.size()||!std::equal(x.type_id.begin(),x.type_id.end(),staticRowTypeId.begin())||x.version!=staticRowSchemaVersion||x.id!=y.id()||x.name!=y.name()||x.active!=y.active()||x.scores.size()!=size_t(y.scores_size())||x.payload.size()!=y.payload().size())abort();for(size_t j=0;j<x.scores.size();++j)if(x.scores[j]!=y.scores((int)j))abort();for(size_t j=0;j<x.payload.size();++j)if(x.payload[j]!=(uint8_t)y.payload()[j])abort();}};
  auto flatTaggedUnpack=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!v.VerifyBuffer<fb::TaggedStaticCorpus>(nullptr))abort();auto*root=flatbuffers::GetRoot<fb::TaggedStaticCorpus>(p.data);std::unique_ptr<fb::TaggedStaticCorpusT> o(root->UnPack());if(o->rows.size()!=size_t(stat.rows_size()))abort();for(const auto&row:o->rows){if(row->type_id.size()!=staticRowTypeId.size()||!std::equal(row->type_id.begin(),row->type_id.end(),staticRowTypeId.begin())||row->version!=staticRowSchemaVersion)abort();}readSink=readSink^o->rows.size();};
  auto flatTaggedUnpackWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!v.VerifyBuffer<fb::TaggedStaticCorpus>(nullptr))abort();auto*root=flatbuffers::GetRoot<fb::TaggedStaticCorpus>(p.data);std::unique_ptr<fb::TaggedStaticCorpusT> o(root->UnPack());StaticCorpusHasher hash;hash.beginRows(o->rows.size());for(const auto&row:o->rows){hash.addTypeId(std::string_view(reinterpret_cast<const char*>(row->type_id.data()),row->type_id.size()));hash.addSchemaVersion(row->version);hash.beginRow(row->id,row->name,row->active,row->scores.size());for(auto value:row->scores)hash.addScore(value);hash.addPayload(std::string_view(reinterpret_cast<const char*>(row->payload.data()),row->payload.size()));}const auto value=hash.finish();if(value!=expectedTaggedHash)abort();readSink=readSink^value;};
  auto flatTaggedDirectWalk=[&](const std::vector<uint8_t>&w){auto p=unwrapExternal(w);flatbuffers::Verifier v(p.data,p.size);if(!v.VerifyBuffer<fb::TaggedStaticCorpus>(nullptr))abort();auto*root=flatbuffers::GetRoot<fb::TaggedStaticCorpus>(p.data);StaticCorpusHasher hash;hash.beginRows(root->rows()->size());for(size_t i=0;i<root->rows()->size();++i){auto*row=root->rows()->Get(i);requireFlatTaggedRow(row);hash.addTypeId(std::string_view(reinterpret_cast<const char*>(row->type_id()->data()),row->type_id()->size()));hash.addSchemaVersion(row->version());hash.beginRow(row->id(),row->name()->string_view(),row->active(),row->scores()->size());for(size_t j=0;j<row->scores()->size();++j)hash.addScore(row->scores()->Get(j));hash.addPayload(std::string_view(reinterpret_cast<const char*>(row->payload()->data()),row->payload()->size()));}const auto value=hash.finish();if(value!=expectedTaggedHash)abort();readSink=readSink^value;};
  measure("flatbuffers-static-nested-tags-envelope-verified-unpack-only",flatTaggedEnvelopeEncode,flatTaggedUnpack,flatTaggedVerify,rounds,iterations);
  measure("flatbuffers-static-nested-tags-envelope-verified-unpack-walk",flatTaggedEnvelopeEncode,flatTaggedUnpackWalk,flatTaggedVerify,rounds,iterations,false);
  measure("flatbuffers-static-nested-tags-envelope-verified-direct-walk",flatTaggedEnvelopeEncode,flatTaggedDirectWalk,flatTaggedVerify,rounds,iterations,false);

  google::protobuf::Value richValue; richValue.mutable_struct_value()->CopyFrom(rdoc);
  auto flexEncode=[&]{ flexbuffers::Builder b; flexValue(b,richValue); b.Finish(); return b.GetBuffer(); };
  auto flexVerify=[&](const std::vector<uint8_t>&w){ auto root=flexbuffers::GetRoot(w); if(!flexMatches(richValue,root))abort(); };
  measure("flexbuffers-rich-direct",flexEncode,[&](const auto&w){auto root=flexbuffers::GetRoot(w);readSink=readSink^flexWalk(root);},flexVerify,rounds,iterations);
  return 0;
} catch(const std::exception&e){std::cerr<<"error: "<<e.what()<<"\n";return 2;}
