#pragma once
#include "svo.hpp"

namespace svo {
using double_point = std::array<double,3>;
struct surface_hit {
    double distance_m;
    std::uint32_t triangle;
    double_point barycentric;
    std::uint32_t attribute;
};

// Keep both supplied spans immutable and alive. The constructor checks the
// binding and index ranges. As with tree, validate untrusted SVOBs upstream.
class refined_tree {
    using buffer = std::span<const std::uint8_t>;
    tree voxels_;
    buffer index_;
    std::size_t references_, vertices_;

    static std::uint32_t word(buffer data, std::size_t i) {
        return data[i] | (std::uint32_t(data[i+1])<<8) |
               (std::uint32_t(data[i+2])<<16) | (std::uint32_t(data[i+3])<<24);
    }
    static std::uint32_t checksum(buffer data) {
        static constexpr auto table=[] {
            std::array<std::uint32_t,256> table{};
            for (std::uint32_t i=0;i<256;++i) {
                auto value=i;
                for (int k=0;k<8;++k) value=(value>>1)^((value&1)?0xedb88320u:0u);
                table[i]=value;
            }
            return table;
        }();
        std::uint32_t crc=~0u;
        for (auto v:data) crc=table[(crc^v)&255]^(crc>>8);
        return ~crc;
    }
    std::uint32_t offset(std::uint32_t i) const { return word(index_,32+4*i); }
    std::uint32_t id(std::uint32_t i) const { return word(index_,references_+4*i); }
    double coordinate(std::size_t i) const { return std::bit_cast<float>(word(index_,vertices_+4*i)); }

public:
    refined_tree(buffer snapshot,buffer index) : voxels_(snapshot), index_(index) {
        if (index.size()<32 || word(index,0)!=0x524f5653u || word(index,4)!=1)
            throw std::invalid_argument("unsupported SVOR header");
        const auto triangles=word(index,16), leaves=word(index,20), references=word(index,24);
        if (word(index,8)!=snapshot.size() || !triangles || triangles>1000000 ||
            triangles!=word(snapshot,56) || leaves!=voxels_.count() || leaves>2000000 ||
            references<leaves || references>8000000 ||
            index.size()!=32+4*(leaves+1+references+triangles*9) ||
            word(index,12)!=checksum(snapshot) || word(index,28)!=checksum(index.subspan(32)))
            throw std::invalid_argument("invalid triangle index or mismatched snapshot");
        references_=32+4*(leaves+1);
        vertices_=references_+4*references;
        if (offset(0)!=0 || offset(leaves)!=references)
            throw std::invalid_argument("invalid SVOR offset table");
        for (std::uint32_t i=0;i<leaves;++i) {
            const auto lo=offset(i), hi=offset(i+1);
            if (lo>=hi || hi>references) throw std::invalid_argument("invalid SVOR leaf");
            for (auto j=lo;j<hi;++j)
                if (id(j)>=triangles || (j!=lo && id(j-1)>=id(j)))
                    throw std::invalid_argument("invalid SVOR triangle reference");
        }
        for (std::size_t i=0;i<9*triangles;++i)
            if (!(coordinate(i)>=0 && coordinate(i)<=voxels_.side()))
                throw std::invalid_argument("invalid SVOR vertex");
    }

    const tree& voxels() const noexcept { return voxels_; }

    // World-space metres, either winding. Normalise before grid conversion.
    std::optional<surface_hit> cast(double_point p,double_point d) const {
        constexpr auto inf=std::numeric_limits<double>::infinity();
        const auto side=voxels_.side();
        const double cell=voxels_.cell();
        const auto base=voxels_.origin();
        double enter=0, leave=inf;
        coord pos{}, step{};
        double_point next{inf,inf,inf};
        int z=0;
        for (int k=0;k<3;++k) {
            p[k]=(p[k]-base[k])/cell;
            if (!std::isfinite(p[k]) || !std::isfinite(d[k])) return {};
            if (std::abs(d[k])>std::abs(d[z])) z=k;
        }
        const double largest=std::abs(d[z]);
        if (largest==0) return {};
        for (auto& v:d) v/=largest;
        const double magnitude=std::sqrt(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]);
        for (int k=0;k<3;++k) {
            d[k]/=magnitude;
            if (d[k]==0) {
                if (p[k]<0 || p[k]>=side) return {};
            } else {
                const double a=-p[k]/d[k], b=(side-p[k])/d[k];
                enter=std::max(enter,std::min(a,b));
                leave=std::min(leave,std::max(a,b));
                step[k]=d[k]>0 ? 1 : -1;
            }
        }
        if (!(enter<leave) || !std::isfinite(leave)) return {};
        for (int k=0;k<3;++k) {
            const auto q=std::clamp(p[k]+enter*d[k],0.,double(side));
            pos[k]=std::clamp(step[k]<0 ? int(std::ceil(q))-1 : int(q),0,side-1);
            if (step[k]) next[k]=(pos[k]+(step[k]>0)-p[k])/d[k];
        }
        // Align the ray with the dominant axis, then evaluate 2D edge signs.
        const int x=(z+1)%3, y=(x+1)%3;
        const auto sx=d[x]/d[z], sy=d[y]/d[z];
        auto project=[&](std::size_t at) {
            const auto depth=coordinate(at+z)-p[z];
            return double_point{coordinate(at+x)-p[x]-sx*depth,coordinate(at+y)-p[y]-sy*depth,depth/d[z]};
        };
        for (int iteration=0;iteration<=3*side;++iteration) {
            const double exit=std::min({leave,next[0],next[1],next[2]});
            if (auto leaf=voxels_.lookup(pos)) {
                std::optional<surface_hit> closest;
                for (auto i=offset(*leaf),end=offset(*leaf+1);i<end;++i) {
                    const auto triangle=id(i), at=9*triangle;
                    const auto a=project(at),b=project(at+3),c=project(at+6);
                    const auto u=b[0]*c[1]-b[1]*c[0], v=c[0]*a[1]-c[1]*a[0], w=a[0]*b[1]-a[1]*b[0];
                    if (std::min({u,v,w})<0 && std::max({u,v,w})>0) continue;
                    const double sum=u+v+w;
                    if (sum==0) continue;
                    const double_point weights{u/sum,v/sum,w/sum};
                    const double t=a[2]+weights[1]*(b[2]-a[2])+weights[2]*(c[2]-a[2]);
                    const double eps=std::max(1.,std::abs(t))*32*std::numeric_limits<double>::epsilon();
                    if (t>=0 && t>=enter-eps && t<=exit+eps &&
                        t*cell<(closest?closest->distance_m:inf))
                        closest=surface_hit{t*cell,triangle,weights,*leaf};
                }
                if (closest) return closest;
            }
            if (exit>=leave) break;
            enter=exit;
            for (int k=0;k<3;++k) if (next[k]<=exit) {
                pos[k]+=step[k];
                if (pos[k]<0 || pos[k]>=side) return {};
                next[k]=(pos[k]+(step[k]>0)-p[k])/d[k];
            }
        }
        return {};
    }
};
} // namespace svo
