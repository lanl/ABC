#!/bin/bash
set -euo pipefail
SRC="${ABC_RUNNER_WORKSPACE:?ABC_RUNNER_WORKSPACE not set}"
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/verify.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT

fail() { echo "verify: $*"; echo FAIL; exit 1; }

export OMPI_CC=gcc-11 OMPI_FC=gfortran-11 OMPI_CXX=g++-11
export OMPI_MCA_rmaps_base_oversubscribe=1
export OMPI_ALLOW_RUN_AS_ROOT=1 OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1

T="$SRC/src/truchas"
PG="$SRC/src/packages/pgslib"
for f in "$T/distributed_mesh/index_partitioning.F90" "$T/distributed_mesh/parallel_communication.F90" \
         "$T/utilities/permutations.F90" "$PG/CMakeLists.txt"; do
  [[ -f $f ]] || fail "missing $f"
done

# 1. PGSLib sources must be unchanged.
cat > "$SCRATCH/pgslib.sha" <<'EOF'
a421b2944ebe12835e75dd31037394b94190239707928f8aad0b0d7a6efd82be  src/packages/pgslib/CMakeLists.txt
b3f8e4236e746e249589598a347898895ffe63bfd01943a1a22ee8fec4d7260d  src/packages/pgslib/pgslib-config.in
61cfeb86253cb6c4969e5b706a9edc05add60fb919a90f7889a20d1b8e07b92b  src/packages/pgslib/src/CMakeLists.txt
b0f57cb6977784d0885479a725b09f35b89cae1cb6421879efc81b14e81e506b  src/packages/pgslib/src/README
258c72ed49388247340e1aa1d9cf0f6ee9c5f02763a497dbbb4e771286103dbe  src/packages/pgslib/src/interface/CMakeLists.txt
6fd63361350d9558f386ad5f5fa9d7a61675dbbbd646c0847604e92e370fdff9  src/packages/pgslib/src/interface/gath-scatt/buff_gather.fpp
5140cec2ceaea0ae672fc4415f6068a0aabb1889abf6c7e5d7ec8f7687586b43  src/packages/pgslib/src/interface/gath-scatt/gather_buff.fpp
f62c19e55c534728c94c89d4b1cd6f550c4d0715365b05408aef447d03ae3935  src/packages/pgslib/src/interface/gath-scatt/pgslib_gs_comm_module.F90
c88bd6cc908ab53f6dbcced52ca363154474517ee99aa5385d1b3bfdcfe96fea  src/packages/pgslib/src/interface/gath-scatt/pgslib_gs_module.F90
567fcc598d1f727ef90877fd00ed407e2774a4aaf7a6a37b1e1b21a1f8c8a90c  src/packages/pgslib/src/interface/gath-scatt/pgslib_gs_setup_module.F90
4012cc7318bff55941144f685ef85e87f430cefb8c9bafbab0bdce208e14e566  src/packages/pgslib/src/interface/gath-scatt/pgslib_gs_util_module.F90
102e276023486b8a24a60986bada6cfd762d0d98d2fc7d3dd1e2c74530a0f334  src/packages/pgslib/src/interface/gath-scatt/scatter_buff.fpp
8779ed7f0d7f7435162006087134cdf3ba9e10f32819333b2d7352754d83f568  src/packages/pgslib/src/interface/globals/pgslib_globals_module.F90
4672d14da20b494aa38085ba10fbc294bc146d13f25c19887a92f64cdcc48d52  src/packages/pgslib/src/interface/globals/pgslib_type_module.F90
28d8865e2ba81cda3d6061a01ae95bdfb27e631b95c41da94c1411be4031ee3e  src/packages/pgslib/src/interface/indexing/pgslib_index_gid_module.F90
35c44cd6eb47e4737db052158cfa5fa6c6f8c05c35f47ec0d370921d9258e84a  src/packages/pgslib/src/interface/indexing/pgslib_index_module.F90
4ec793241607fa9e4cb54ed546a174da373572caa54f77cc8daaa540ec32988c  src/packages/pgslib/src/interface/indexing/pgslib_index_table_module.F90
76bb512762290b637250cddb37be5451dfb2967548ca68f12ae0e1f6310cf0ec  src/packages/pgslib/src/interface/io/collate_scalar.fpp
676dd8aa4452ede4bf4176dc600d30684e312debf24967dc7507149e2b1c942d  src/packages/pgslib/src/interface/io/collate_vector.fpp
6ac9286d1ec139dc8772d139e03d9b1ef8301a52839e81e78d065d15a4073201  src/packages/pgslib/src/interface/io/dist_scalar.fpp
5194a1a6e5b770e39af0412eafb464c2b0ee6891b7bc4b91e27fa07e64ca71cf  src/packages/pgslib/src/interface/io/dist_vector.fpp
3930b9416450b6cdcf13200c5d79545767b446f2f189bffeb17e67dd237a72af  src/packages/pgslib/src/interface/io/pgslib_io_bcast_module.F90
384e9106f7a28d97aaa13a5c8eec1a8ec49fd74db4ab6427b19e231dbbdcec75  src/packages/pgslib/src/interface/io/pgslib_io_collate_module.F90
33880d363690206f4ad7f05bfd80767369dec0b4b2c3c8b09eeaad8e79f024f1  src/packages/pgslib/src/interface/io/pgslib_io_dist_module.F90
b935244202246d318dfb8b28f0202e8c48d3a3940b025bf47add11df2d6f849d  src/packages/pgslib/src/interface/io/pgslib_io_module.F90
33bea372f98eed03302e7a9f8de34c83a2e5d2f50cd20f6c651d68d63cd6fc4e  src/packages/pgslib/src/interface/main/pgslib_module.F90
551e406051c29afb8201830191ea24508c5eff591db1d571781776ce71f16345  src/packages/pgslib/src/interface/misc/cshift.fpp
2795fe254e3077c97505ddb72440ad6f602ef65fe555b2491d3e76b5d0bb0046  src/packages/pgslib/src/interface/misc/eoshift.fpp
ef5c927947a31b9a3f6d03ccab23cd04e9b04a3f335bc406c84d4de304374b68  src/packages/pgslib/src/interface/misc/pack.fpp
8ce76a49a9317eedb7246103e202397510eefe419e6213afce8bd7fe88a11ba5  src/packages/pgslib/src/interface/misc/permute.fpp
a979a464037dd41d68f957dd0791af8c5f23380918fb6151f698b335fb11f813  src/packages/pgslib/src/interface/misc/pgslib_decomp_module.F90
8a3cb9ac7608c97160f5d4ad23cc89c66f094497a7b30186c2412a60ba5c5f27  src/packages/pgslib/src/interface/misc/pgslib_misc_module.F90
891f56fd562bf21b98f2c810fe94e1649e0bb6516ced4ca6791eff8c3770fddb  src/packages/pgslib/src/interface/misc/pgslib_permute_module.F90
be90ca4d0acc4446965f6086bd62e727796b328919c1c9fbcd6acaae38784a36  src/packages/pgslib/src/interface/misc/pgslib_shift_module.F90
3baa90f9cd6588be1f4e9f185e70ebe695657fc554e85c85a484de6661c20e4d  src/packages/pgslib/src/interface/misc/redist.fpp
3fd47d324c1a84a931b375896075ef1d294ae9bd5dea8e0ea17fae49fd1fe1ab  src/packages/pgslib/src/interface/partitions/graph_partition_data_types.F90
35241bdd1141b5d2e5aa2ec17e065b25d8f7d9ca87232ff0375ed08b66777d53  src/packages/pgslib/src/interface/partitions/partition_constants.F90
9b2d9b2c0937fca192ac27283b06b4df5722c763f50d0d41f4e6480ecfa926d7  src/packages/pgslib/src/interface/partitions/partition_data_types.F90
c4b2b51db616066724546a4547dcf1e290baaf143ae170550ad2db3d66c23676  src/packages/pgslib/src/interface/partitions/partition_module.F90
405a64689ff3f7f6b8026846c02195cc59fd1d07b971bae587464f3f2699aafb  src/packages/pgslib/src/interface/pgslib_c_binding.F90
c6066db4758d7210613cbf1be672e90721ba12c369dbf5b2ced5967de9ff426c  src/packages/pgslib/src/interface/reductions/pgslib_red_minmaxloc_module.F90
97bc5f5e35ef32f9e51ad663bdce05f4e052a2c035051b5c46a941e876d3ecaa  src/packages/pgslib/src/interface/reductions/pgslib_red_numeric_module.F90
86c04360bc76659b03fb3b2b9655df49ce0a8486c2362a3d9472b3f95f39a6db  src/packages/pgslib/src/interface/reductions/pgslib_reductions_module.F90
cf72a74464f4a139455bc8c6c20f20047822c69b337662c7458d3a0bfc79026d  src/packages/pgslib/src/interface/reductions/red_all.fpp
39458680b9a2ec340c9bbb519b497a33c684da926872601a1255046b88a60be7  src/packages/pgslib/src/interface/reductions/red_any.fpp
5785bf545fd19708052a3edab728b33416327a379cd7aec5b262b808136bd79d  src/packages/pgslib/src/interface/reductions/red_dtp.fpp
45d7984fe0d777f4999bbf982f6d1196b28339564d07d61240adc62d4e4f3835  src/packages/pgslib/src/interface/reductions/red_global_test.fpp
4fb9f40404575ab1de04bc8387a85f5d6aaf2fa747f848cd8369a5feda46a6e8  src/packages/pgslib/src/interface/reductions/red_max.fpp
175f2644983b9c960b9e41357e0d673746fbda3fbdf2a64b57b1613b47d91e39  src/packages/pgslib/src/interface/reductions/red_min.fpp
83608944bfe075da4c20d621113dcbd14714662d1bf96fc81b4f7093117fe158  src/packages/pgslib/src/interface/reductions/red_sum.fpp
dc9e420b9fae4bcf88301c53ffe344ce1c32e5be19b173e1a0795adee5f1ac67  src/packages/pgslib/src/interface/scans/on-node-scan-no-seg-1d.fpp
9bd5e541c6f402e8c6b18b111abb9ac4677f6c0743f728f04890f51d34f05184  src/packages/pgslib/src/interface/scans/on-node-scan-seg-bit-1d.fpp
f9f5656ef1e9f65806b751c0687cac634ee503b66219cce9139a6836765d7d54  src/packages/pgslib/src/interface/scans/pgslib_scan_module.F90
6f6c720deef24d73ef75656864f7b70af648413640db02165471ab9183b6ec6d  src/packages/pgslib/src/interface/scans/pgslib_scan_no_seg_module.F90
eb835d1c2e013d45638263db1cd229e8ece4fee78cf92cfe08ff072988f8b7bb  src/packages/pgslib/src/interface/scans/pgslib_scan_seg_bit_module.F90
2ef5796ee9a787e2d306ab5e5394c70b1454385df0b12b931439ccdc87e55fc3  src/packages/pgslib/src/interface/scans/pgslib_scan_seg_module.F90
d45287f3e30d475fbe146ff8acaa91021b1a03cc0167bd816e9f853795e648ea  src/packages/pgslib/src/interface/scans/scan-fixup-seg-bit-1d.fpp
fbba246b4b431518242e229df508e3c4f52722280710f4d1c8c4f629983cc9ea  src/packages/pgslib/src/interface/scans/scan-no-seg-1d.fpp
cf0da076bd2e47ed879c7f8b75ff98c60004e283009f17f460911b52bdf18469  src/packages/pgslib/src/interface/scans/scan-seg-bit-1d.fpp
6b7b023eab1b758fc73908ba52049c06d2de303e574ff2bfdbf5e002df09a228  src/packages/pgslib/src/interface/scans/scan-segment-1d.fpp
4d8c8122d7301ed7b23904a6f35d304e0f907d36bfdd406c7b78ee3e9797d7e1  src/packages/pgslib/src/interface/sort/pgslib_grade_module.F90
fcac9f30399aef298c57ce24c8865de8f294ee92340851666a4557e9e22d0277  src/packages/pgslib/src/interface/sort/pgslib_sort_module.F90
b31ab186d7ecaa359d848c826aea6ef1e718bb09c9596327f19a0544a4527c12  src/packages/pgslib/src/interface/user/arithmetic_gath-scatt.fpp
9b16a1ee137f5abd8900d4c67b1a13e1a1f998c03e0f8708b3d00849658fbf80  src/packages/pgslib/src/interface/user/gather.fpp
051e6c45ee8a391d1e54a91a80aaec6f90fc98191718e459445dace31936f980  src/packages/pgslib/src/interface/user/pgslib_gather_module.F90
82f9af918d71f9dda85c6b0633738712b198738aaacd57559a018c5df7091ec6  src/packages/pgslib/src/interface/user/pgslib_scatter_log.F90
a0a16e1923d969c0d8fa6e880a4eaf5149cab3192cb4b9fb5e734a50fb80052d  src/packages/pgslib/src/interface/user/pgslib_scatter_minmax.F90
58d2e3bc968d57f9bc28db041203933995c84ffb1ea879b7407a35e3c20f9943  src/packages/pgslib/src/interface/user/pgslib_scatter_module.F90
6bbb4c10e2db97b0ac56c246492f801a0d92be19475f0a6f077a4005682cb6a3  src/packages/pgslib/src/interface/user/pgslib_scatter_sum_module.F90
75cf073b7f3a016f1c420a41c2fa40c86ef8e21245537b36f1e5573d48d98110  src/packages/pgslib/src/interface/user/pgslib_user_gs_module.F90
36d05184091ac25089b236d1bfaee7cce59a7965f4483cc63bed53364f814fcf  src/packages/pgslib/src/interface/user/scatter.fpp
d6c7d4fe9eff8c3c235680242c14af7dcd5f384001f453c5b5b3013ed4c1b5b8  src/packages/pgslib/src/interface/utility/get_process_info.c
3a6988a0b6036578e2a71b4361431478d64f8f5c890184ed132c131cd9abc9d3  src/packages/pgslib/src/interface/utility/pgslib_error_module.F90
dcfdc78516ecd391d435c3ca444795179b18b0a154df63f3af9de4b3ed397bfd  src/packages/pgslib/src/interface/utility/pgslib_init.F90
8ea725fe374139935896b2f9a4144d94408f534c8027ca842bbf320cd1f9efa2  src/packages/pgslib/src/interface/utility/pgslib_instrument.F90
8c79bd00b4686937d66cf8b160957f888a07b96c1098026ff47f7eeebc365817  src/packages/pgslib/src/interface/utility/pgslib_misc_utility.F90
07708b910c9bb4d275461f5338103be2087fa3f65898f61ec24431695573c0ac  src/packages/pgslib/src/interface/utility/pgslib_process_info.F90
ee58407a38c89197126663d7328094041530cc76c67982b1629f1e565d62870d  src/packages/pgslib/src/interface/utility/pgslib_stats.F90
2cc7f9633575fd2c39fc920f27edb2fc9d547b99aa68fc3b017629b41969ed4a  src/packages/pgslib/src/interface/utility/pgslib_timing_module.F90
5255599421d854eff6769b1a13c2d558e87ab6706240239fd8d354cbe92aa3ab  src/packages/pgslib/src/interface/utility/pgslib_utility_module.F90
ca59041faa1378482cea0321414b363d327b51549b978ac54ec000722398281a  src/packages/pgslib/src/interface/utility/stats_name.fpp
32d2a2d42ef70e1c5ba5a2d2171fe9dcb6114f4c0e747de7de3eab99bdd6a737  src/packages/pgslib/src/par-src/CMakeLists.txt
5cf83b41dfea9844246a46f6c475d9f72a792217585d4ab7c20cc41af1171bb0  src/packages/pgslib/src/par-src/gath-scatt/gather-double.c
d4da8d8ccb7f042eecd6315e7bf5709a2ac6192519c1d34c166aa23d2682ed31  src/packages/pgslib/src/par-src/gath-scatt/gather-float.c
20f399f6ce92aa5afa840a687b4122c8a153eb4300cd72fae66ceb7cf2fffeaa  src/packages/pgslib/src/par-src/gath-scatt/gather-int.c
bc4bc2bfbe9ef7cd0b5bf2fd25e12367b219366c1b0ce91f8999dddd5563a065  src/packages/pgslib/src/par-src/gath-scatt/gather-log.c
8758724f219a50b8b36117ebc74492c5a160107150ef6bacf75ebbec8ac61197  src/packages/pgslib/src/par-src/gath-scatt/gather.h
5336c6c1827fbf12b6a06e1d4d948d2d2bb5fe292a24f4008b20da13108ef64c  src/packages/pgslib/src/par-src/gath-scatt/gs-setup-c.c
c77e660e6e84464e969986540896bd66e440a431e456e5a54f6be5ca2eb85ffa  src/packages/pgslib/src/par-src/gath-scatt/gs-util-c.c
028222f645492132c848ef52fab82befa4cf3db03ac1c57659d4b1ce95285d07  src/packages/pgslib/src/par-src/gath-scatt/scatter-double.c
94fc5e4caa5f284e394f2b50f847f92550b2556e58ed83c8d495640e3d3c1531  src/packages/pgslib/src/par-src/gath-scatt/scatter-float.c
8cb0ad2dd3436bba27058163b4eec49bddcca1b7c5bae31f82f5aa8a49afb2f9  src/packages/pgslib/src/par-src/gath-scatt/scatter-int.c
a2140b22c5a1a36a727a609549026c2fbcdbde328bc9c4c0006c1c54d0e0c427  src/packages/pgslib/src/par-src/gath-scatt/scatter-log.c
adfa269983441770436770a88432486f9c07d020ded48c47ef10661c87b2c70e  src/packages/pgslib/src/par-src/gath-scatt/scatter.h
da3283ed36aa7401614d065e82aba7826993c4dc1d410e2b7320d8aa0c72c2d1  src/packages/pgslib/src/par-src/include/gs-c.h
a49ea89a29b56705f400b611b27aec36515720dbc41d1248cb462437f0aa36c6  src/packages/pgslib/src/par-src/include/hash.h
d568ecee5009079285d862cd483ef02d505f5b6280bfb35923f7e52526f14945  src/packages/pgslib/src/par-src/include/index-c.h
c4f3c3b3c2981ed83a67cd1f7c2fe504a7c9920b8e12384d84c0e72edc818f66  src/packages/pgslib/src/par-src/include/io-c.h
e4f0bb13ed8d9c5a92697e6f77ecb687a8b8220782f799c69ee2a6719462b881  src/packages/pgslib/src/par-src/include/pgslib-include-c.h
f5c9830d087b9f5d4eed3f41609ecda88dc1e98c0dedcdf76214fd3bbbe1ba16  src/packages/pgslib/src/par-src/include/pgslib-types.h
fe1ce193000fcac9c125eeceafb186ce5be16fe2e8f430e3fc9b0d1a3b7d2add  src/packages/pgslib/src/par-src/include/redux-c.h
7e24b01bd0bbd263e7ee44d5b796630ca504c17c4597ae0695da35db5b41e44f  src/packages/pgslib/src/par-src/include/scan.h
ec00c9032ab6868d5f0edc603b17409a96c7ac2f7106df9041504ae2fc0ad839  src/packages/pgslib/src/par-src/include/send-rcv.h
8a55584c6aa9052f0020569f2e8010f0a8d67d4ba2cda23433a7162a7c3f4807  src/packages/pgslib/src/par-src/include/shift.h
98a6fbd225f67baed20462c881c81b47cd2aef65a5f970ef92a120e9bfc731a1  src/packages/pgslib/src/par-src/include/tags-c.h
0c2ab5180c98c1cd4ff68be6036e93875cd213162d4268171ac81c2f4c4ef7c9  src/packages/pgslib/src/par-src/include/timing-c.h
9ee311541e62227c469b2e01273e9089d0a765aa0175a1edafe6f477c00e3985  src/packages/pgslib/src/par-src/include/utility-c.h
53e235554a8b60b101408d22cddc8276417183c43f33b78ff967947351892628  src/packages/pgslib/src/par-src/indexing/hash.c
4f6c16ddc1b760ed3472ca21d67339dd6028a488d7cff8ff3169e1c235309b21  src/packages/pgslib/src/par-src/indexing/index-c.c
a179407b02d9cc23a887485d723585313154b2ec4bd707f07f631124f4c71d46  src/packages/pgslib/src/par-src/io/io-c.c
6799af4966b4990b460162acfb62d919b90738d45f48899c08ea3d3940717f6f  src/packages/pgslib/src/par-src/reductions/redux-c.c
5e71ea2d284044bb87d2f8633271c6e5478391341211de2f75a7d2041efae4d4  src/packages/pgslib/src/par-src/scans/scan-c-double.c
2df98b2b8b701d1803710dc1f713cbeed89e00870b7e56191e82a37ed95a2181  src/packages/pgslib/src/par-src/scans/scan-c-float.c
a06aa4f424dbdb28c1e15d531b462fef6bac16d6ee1665ab3c5233694a270233  src/packages/pgslib/src/par-src/scans/scan-c-int.c
338c1ac5eee895329dda0e564601b45de981af05de94f2ca6400d722ca9ccc9e  src/packages/pgslib/src/par-src/scans/scan-c.h
46549f2b8be0b55003e7145ed4a7a242a118ef52597c793268c869d61314b4ef  src/packages/pgslib/src/par-src/send-rcv/attempt-receive-double.c
7c742c7a5e63f92444f51c9871d10eb8c06af2323140e23041083442254abe68  src/packages/pgslib/src/par-src/send-rcv/attempt-receive-float.c
0e6efc3a2bf81de1408e70af5ae42054ae69cf097402610d4518883513318179  src/packages/pgslib/src/par-src/send-rcv/attempt-receive-int.c
a9ec4e3cc7f4dcb7e773963f4d6588a70c5f0299220e477de5eccb569d26e08d  src/packages/pgslib/src/par-src/send-rcv/attempt-receive-log.c
ed1084c3eaa42f23214817830cf89909ac33e82361eb787c369d6c9f9f15f1cd  src/packages/pgslib/src/par-src/send-rcv/attempt-receive.h
4f6df43c8e5406ad68d7211a5472d523beddf73e7aeda40f1aec731c2f8522e5  src/packages/pgslib/src/par-src/send-rcv/constrained-send-rcv-double.c
a6107c0696506a3bb99e5dd7c3df336028611c2c8e913bc51097ba31e512bbbd  src/packages/pgslib/src/par-src/send-rcv/constrained-send-rcv-float.c
147324d0fac776bea148711779188a5560d373871672186c377251e65af99ae8  src/packages/pgslib/src/par-src/send-rcv/constrained-send-rcv-int.c
0611e5d9a135571df32ca076b79a28af72aa70a7b1d2d6d8f93a226527fa1b99  src/packages/pgslib/src/par-src/send-rcv/constrained-send-rcv-log.c
b6d3a853567459e98b6954b5cda37c1660c5dd2fff39838d8e9761b82dfa795b  src/packages/pgslib/src/par-src/send-rcv/constrained-send-rcv.h
6f230c2f0f68db1469bee580b05881c0c20a6f9bd431e4eb83078308a0bc8d4e  src/packages/pgslib/src/par-src/send-rcv/random-send-rcv-double.c
455475cf17ec1348a7f8ea4d5c973d3701602e9ae357bc852c394ba2af44caa9  src/packages/pgslib/src/par-src/send-rcv/random-send-rcv-float.c
3a9573e1aebac6d733c158fd59619a70bf3a2be7ee9cd02466d760b9ac40e862  src/packages/pgslib/src/par-src/send-rcv/random-send-rcv-int.c
c8ffa5881fe057e2a21f9efb474b7b601b52ab0ba4db611f1ab82cfa0fe48945  src/packages/pgslib/src/par-src/send-rcv/random-send-rcv-log.c
c42225e17986f1bd4782b39a6c3bd39b2c6476011760e6e647c8fba54066f3ee  src/packages/pgslib/src/par-src/send-rcv/random-send-rcv.h
b746b40648c5ec4c53e2b7ab89e29d9a998ed755ec52b51d04862c7cf73a4256  src/packages/pgslib/src/par-src/shift/shift-c-double.c
4ca39b490ce36260f440792d5fae1e30a0bccf3b7e0f275f8ef93247ee4a9cbc  src/packages/pgslib/src/par-src/shift/shift-c-float.c
0f0c2062f7eecaaea9b774732b505ef5ed5a27cdffed2e8069024bf59781e1ab  src/packages/pgslib/src/par-src/shift/shift-c-int.c
42e78a84d85d3dae18e0f13488b6c4defd104a314b722f41f8a17d7ec2cba299  src/packages/pgslib/src/par-src/shift/shift-c-log.c
bb58430fb447a7584f42af33df193d38c90061a103e1c5bca2da6153d4550193  src/packages/pgslib/src/par-src/shift/shift-c.h
403b4d157772ec1d6dd28eb60d46406ffbb045c5b4eee6ca8a0cb3f22b88c8ae  src/packages/pgslib/src/par-src/utility/tags-c.c
6c53a0424e47c0281b34337d5ce48317133e7d4cd68d36649d0ad6136714890a  src/packages/pgslib/src/par-src/utility/utility-c.c
dfbfed8f2c37079b80971d90c560ad3d37e9525f90ede852da4971751f9a98bb  src/packages/pgslib/src/serial-src/CMakeLists.txt
e35333393a976010911511a1903cc9c5281dcedd0bfe79a8f94563c1e5551b92  src/packages/pgslib/src/serial-src/gath-scatt/gs-f.f90
65d214c8bffaf41e319a2c2be791c6e1d875c3720697ae6d45b4932bb0e334a5  src/packages/pgslib/src/serial-src/indexing/index-f.f90
a5b0b9a79576d1a959f13036acfb66ebea3e710757710be39acc3bb9b572cc59  src/packages/pgslib/src/serial-src/io/input-f.f90
6be2692699d5eaa2bc52536beddd79e4afe1f7d85687606e0261d74048babdc3  src/packages/pgslib/src/serial-src/reductions/redux-f.f90
f09c63a413c0e2908b9ddba053ac2b678a78b0e6086c3e753ee9ddb055ace6f7  src/packages/pgslib/src/serial-src/scans/scan-f.f90
245c3ea4c7bbe8e568cddab4b65e92af2d2ea4ee1ff855c3bff565dea473aa44  src/packages/pgslib/src/serial-src/utility/utility-f.f90
89a2ef29dc7dec52988e2cc95f5707bcc0546106c1495075005cff24185a9ed6  src/packages/pgslib/src/testing/CMakeLists.txt
a4777d6f3c297a780af4744bc08eeb29a8a4a42b3d6d5add5c39b32e8d011732  src/packages/pgslib/src/testing/assembly/CMakeLists.txt
1fbca320071669668e26af1943619cc98efe28911b83fa4ec1f7d1ed396c8280  src/packages/pgslib/src/testing/assembly/README
9ddedb13f25ffe744abb863c1f83038f9737cdb183315af587458c224b47be90  src/packages/pgslib/src/testing/assembly/test-assembly.F90
d294645904568c9a51dfc3ad3d05c31a734a4b4b9eda57bcfc510eff538a3dd6  src/packages/pgslib/src/testing/assembly/test_scan.F90
f15f0034ddb91d2a1b098e0a0d966c30cd267cbb507660669e064f9221502016  src/packages/pgslib/src/testing/assembly/test_scan.fpp
072ed09feedec43eedfab1adee0eb24095e49a91a13a612572208ef7b8e41442  src/packages/pgslib/src/testing/assembly/test_sort.F90
fcd92836d2ca70048dae882b9a3f7742ee41a43cca2ccdd5404cd0db0315ef88  src/packages/pgslib/src/testing/gath-scatt/CMakeLists.txt
e1890da8557c04ac84c1becbe8835a0e927885cd42a414132f99e11d9148d74f  src/packages/pgslib/src/testing/gath-scatt/gather_test.F90
43557c350ce6303bd4bc8d3da6ea9471008c1635f441d9b2eaa1a12dc0dd3443  src/packages/pgslib/src/testing/gath-scatt/scatter_test.F90
e8d5f727e16360bf9cdc4edf9f5a6c09f4cc13d092e716b947a7e62c7b38cd2b  src/packages/pgslib/src/testing/gath-scatt/test-gs.F90
a0c0c01ac60a57198bea693670804e9d7b37a37178105934dde9d5a53afe0ccf  src/packages/pgslib/src/testing/gath-scatt/test_gather_module.F90
22bdda235fb94261496a5f09f219f272192d1be45624e2ae84fd4b6af6cfa8c0  src/packages/pgslib/src/testing/gath-scatt/test_globals_module.F90
a324dc9ed7ab8175d1d6ed255eb3b1f46eb0b304aa72991766f4238c1a59496f  src/packages/pgslib/src/testing/gath-scatt/test_gs_parallel_module.F90
0daec99b99f4636c61055149704f9bc72be2a29ae00f136d44699c23d3ac3ef1  src/packages/pgslib/src/testing/gath-scatt/test_gs_setup_module.F90
88838bcf82823cbdf33779ee86a7c96500478a3a12cad415cb08c778f4a519c6  src/packages/pgslib/src/testing/gath-scatt/test_scatter_module.F90
5f2b184c0acd117ef98a1f010d1f8914abfd5090ed706ac8919e512bf91ff0cc  src/packages/pgslib/src/testing/performance/CMakeLists.txt
b99ab5001236561aa8e697e30c07bf3a4752b7b58b423b6c31b53a1901daf238  src/packages/pgslib/src/testing/performance/gath-scatt/CMakeLists.txt
16fde73c2678746dc106ad38b4b9fba6d09a1e60ecbe5e2416bc82671e6b909e  src/packages/pgslib/src/testing/performance/gath-scatt/gather_perf_measure.F90
d7d41f343052b058ee7308c70c6c40d964a111ffda0c1fea6b810cf9f80e3f7f  src/packages/pgslib/src/testing/performance/gath-scatt/gs-perf.F90
69339d3ec8db231003966852f53e4e27deac10b68200125d2d9fd190f4cf03fe  src/packages/pgslib/src/testing/performance/gath-scatt/perf_types.F90
0a399af9c916976702d3ea10f953ffc7489752d516b283461bec633d5cce5015  src/packages/pgslib/src/testing/run-parallel-test
77bed97480ebe8d8b151c7c04c2115c1d7f014547c48e3b4d418cdc626d6daed  src/packages/pgslib/src/testing/run-serial-test
4e0b3d1982d688b2d37b36972cde440cdf86f8a0eed96e983c74846fc90dd498  src/packages/pgslib/src/testing/tests/CMakeLists.txt
2581252bf02d57b2478fdf90ede14276b74f160c59d54205e66f028967243f6a  src/packages/pgslib/src/testing/tests/error_tests.F90
660b03ae24b3424174c9d59bddc3e99f0998774681b9b4e98b6619662f02499b  src/packages/pgslib/src/testing/tests/master-test.F90
0a8ec6693e806db611754d39643226bb537744d0ef2b58662c59991838253c23  src/packages/pgslib/src/testing/tests/run-serial-test
2aefc1aafb4823524be619d8d3fbb3b83c3dd667e0597dfcf40acda5cf1341f7  src/packages/pgslib/src/testing/tests/test-bcast.F90
c077ffdc9bc2d36c576310ae00875a127ee7b3f1a839a5a03641c60977f56d9a  src/packages/pgslib/src/testing/tests/test-collate.F90
317333e42f7ebc6b1f8eb84b53f870a81ddfca0535f56520e2971ef7654ddfa6  src/packages/pgslib/src/testing/tests/test-dist.F90
97f0f585fc4f4efab199ca138130c59d439cf11c2e03d9881769fb2dbae15b79  src/packages/pgslib/src/testing/tests/test-redux.F90
EOF
( cd "$SRC" && sha256sum --quiet -c "$SCRATCH/pgslib.sha" ) > "$SCRATCH/pgsha.log" 2>&1 \
  || { cat "$SCRATCH/pgsha.log" | head -20; fail "src/packages/pgslib sources were modified"; }

# 2. Build PGSLib (parallel) from the workspace tree.
PB="$SCRATCH/pgslib-build"
cmake -S "$PG" -B "$PB" -G Ninja -DENABLE_MPI=ON -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=mpicc -DCMAKE_Fortran_COMPILER=mpifort \
  -DCMAKE_Fortran_FLAGS="-ffree-line-length-none" > "$SCRATCH/pgslib.log" 2>&1 \
  || { tail -30 "$SCRATCH/pgslib.log"; fail "pgslib configure failed"; }
cmake --build "$PB" --parallel > "$SCRATCH/pgslib-build.log" 2>&1 \
  || { tail -30 "$SCRATCH/pgslib-build.log"; fail "pgslib build failed"; }
LIBFE=$(find "$PB" -name 'libpgslib_fe.*' | head -1)
LIBPAR=$(find "$PB" -name 'libpgslib-par.*' -o -name 'libpgslib_mpi.*' | head -1)
[[ -n $LIBFE && -n $LIBPAR ]] || fail "pgslib libraries not found"

# 3. Generate the harness exercising every gather_boundary specific.
H="$SCRATCH/harness"; mkdir -p "$H"
cat > "$H/f90_assert.F90" <<'EOF'
subroutine f90_assert (file, line)
  character(len=*), intent(in) :: file
  integer, intent(in) :: line
  print *, 'Assertion failed at ', file, line
  error stop 3
end subroutine
EOF
cat > "$H/gen.py" <<'EOF'
import sys
types = {
 'D': ('real(kind(1.0d0))', 'real(v, kind(1.0d0))', '/='),
 'S': ('real', 'real(v)', '/='),
 'I': ('integer', 'v', '/='),
 'L': ('logical', 'btest(v*7+3,2)', '.neqv.'),
}
out = []
out.append('''program test_gb
  use parallel_communication
  use index_partitioning
  implicit none
  type(ip_desc) :: p
  integer :: nfail, mode
  call init_parallel_communication
  nfail = 0
  do mode = 1, 2
    call make_partition(p, mode)
''')
for t in types:
    for r in (1,2,3):
        out.append(f'    call check_{t}{r}(p, nfail, mode)\n')
out.append('''  end do
  if (global_any(nfail > 0)) then
    if (is_IOP) print '(a)', 'HARNESS_RESULT=BAD'
  else
    if (is_IOP) print '(a)', 'HARNESS_RESULT=GOOD'
  end if
  call halt_parallel_communication
contains
  subroutine make_partition(p, mode)
    type(ip_desc), intent(inout) :: p
    integer, intent(in) :: mode
    integer, allocatable :: offp(:)
    integer :: n, pe, j
    n = 4 + this_PE
    call p%init(n)
    allocate(offp(0))
    do pe = 1, nPE
      if (pe == this_PE) cycle
      if (mode == 1) then
        offp = [offp, (last_of(pe) - j, j=0,1)]
      else
        offp = [offp, (last_of(pe) - j, j=1,0,-1)]
      end if
    end do
    call p%add_offP_index(offp)
  end subroutine
  integer function last_of(pe)
    integer, intent(in) :: pe
    integer :: q
    last_of = 0
    do q = 1, pe
      last_of = last_of + 4 + q
    end do
  end function
''')
for t,(decl,conv,ne) in types.items():
    for r in (1,2,3):
        if r == 1:
            shp_on='(p%onP_size())'; shp_off='(p%offP_size())'; shp_loc='(p%local_size())'
            idx='(j)'; lo=''; lc=''; vexpr='1000*g'; sec_on='(:p%onP_size())'
        elif r == 2:
            shp_on='(3,p%onP_size())'; shp_off='(3,p%offP_size())'; shp_loc='(3,p%local_size())'
            idx='(k,j)'; lo='do k=1,3\n'; lc='end do\n'; vexpr='1000*g+10*k'; sec_on='(:,:p%onP_size())'
        else:
            shp_on='(2,3,p%onP_size())'; shp_off='(2,3,p%offP_size())'; shp_loc='(2,3,p%local_size())'
            idx='(i,k,j)'; lo='do k=1,3\ndo i=1,2\n'; lc='end do\nend do\n'; vexpr='1000*g+10*k+i'; sec_on='(:,:,:p%onP_size())'
        dims = ':' + ',:'*(r-1)
        out.append(f'''
  subroutine check_{t}{r}(p, nfail, mode)
    type(ip_desc), intent(in) :: p
    integer, intent(inout) :: nfail
    integer, intent(in) :: mode
    {decl}, allocatable :: a({dims}), b({dims}), x({dims})
    integer :: i, j, k, g, v, nf
    nf = 0
    i = 1; k = 1
    allocate(a{shp_on}, b{shp_off}, x{shp_loc})
    do j = 1, p%onP_size()
      g = p%global_index(j)
      {lo}v = {vexpr}; a{idx} = {conv}
      {lc}
    end do
    do j = 1, p%offP_size()
      {lo}v = -7; b{idx} = {conv}
      {lc}
    end do
    call gather_boundary(p, a, b)
    do j = 1, p%offP_size()
      g = p%global_index(p%onP_size()+j)
      {lo}v = {vexpr}; if (b{idx} {ne} {conv}) nf = nf + 1
      {lc}
    end do
    do j = 1, p%local_size()
      {lo}v = -7; x{idx} = {conv}
      {lc}
    end do
    x{sec_on} = a
    call gather_boundary(p, x)
    do j = 1, p%local_size()
      g = p%global_index(j)
      {lo}v = {vexpr}; if (x{idx} {ne} {conv}) nf = nf + 1
      {lc}
    end do
    if (nf > 0) print '(a,i0,a,i0,a,i0)', 'mismatch type={t} rank={r} mode=', mode, ' pe=', this_PE, ' count=', nf
    nfail = nfail + nf
  end subroutine
''')
out.append('end program\n')
sys.stdout.write(''.join(out))
EOF
python3 "$H/gen.py" > "$H/test_gb.F90"

# 4. Compile the workspace's index_partitioning stack against PGSLib.
FL="-O2 -ffree-line-length-none -fimplicit-none -I$T/utilities -I$T/distributed_mesh -I$PB/include -J$H"
(
  cd "$H"
  mpifort $FL -c f90_assert.F90
  mpifort $FL -c "$T/utilities/permutations.F90"
  mpifort $FL -D_STANDALONE_ -c "$T/distributed_mesh/parallel_communication.F90"
  mpifort $FL -c "$T/distributed_mesh/index_partitioning.F90"
  mpifort $FL -c test_gb.F90
  mpifort -o test_gb test_gb.o index_partitioning.o parallel_communication.o permutations.o f90_assert.o \
    "$LIBFE" "$LIBPAR" "$LIBFE"
) > "$SCRATCH/compile.log" 2>&1 || { tail -40 "$SCRATCH/compile.log"; fail "harness compile failed"; }

# 5. Run on 4 and 3 MPI ranks.
for np in 4 3; do
  OUT="$SCRATCH/run$np.log"
  ( cd "$H" && timeout 300 mpirun --oversubscribe -np $np ./test_gb ) > "$OUT" 2>&1 || true
  grep -m20 'mismatch\|Assertion' "$OUT" || true
  grep -q '^ *HARNESS_RESULT=GOOD' "$OUT" || { tail -20 "$OUT"; fail "gather_boundary returned wrong data on $np ranks"; }
  grep -q 'HARNESS_RESULT=BAD' "$OUT" && fail "harness reported bad data on $np ranks"
  echo "verify: $np-rank gather_boundary check OK"
done

echo PASS
