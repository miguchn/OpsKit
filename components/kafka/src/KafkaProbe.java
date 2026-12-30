import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.stream.Collectors;
import java.util.stream.IntStream;

import org.apache.kafka.clients.admin.Admin;
import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.clients.admin.QuorumInfo;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.Node;
import org.apache.kafka.common.TopicCollection;
import org.apache.kafka.common.TopicPartition;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.apache.kafka.common.serialization.StringSerializer;

/** Compiled once when packaging. Only the Kafka distribution's client libraries are needed. */
public final class KafkaProbe {
    // Reserve time for in-flight producer requests and deletion before the shell's outer timeout.
    private static final long DEADLINE = System.nanoTime() + Duration.ofSeconds(145).toNanos();

    public static void main(String[] args) throws Exception {
        if (args.length != 3 || !List.of("check", "messages").contains(args[2])) {
            throw new IllegalArgumentException("KafkaProbe <cluster.id> <bootstrap.servers> <check|messages>");
        }
        String[] addresses = args[1].split(",", -1);
        if (addresses.length != 1 && addresses.length != 3) {
            throw new IllegalArgumentException("需要一个或三个 Broker 地址");
        }
        Map<Integer, String> expected = new LinkedHashMap<>();
        for (int i = 0; i < addresses.length; i++) expected.put(i + 1, addresses[i]);
        try (Admin admin = Admin.create(Map.of("bootstrap.servers", args[1],
                "request.timeout.ms", 5000, "default.api.timeout.ms", 8000))) {
            var quorum = await(75, () -> check(admin, args[0], expected));
            System.out.printf("通过 · 集群 %s · Broker %s · KRaft 投票节点 %s · Leader %d%n",
                    args[0], expected, expected.keySet(), quorum.leaderId());
            if (args[2].equals("messages")) messages(admin, args[1], addresses.length);
        }
    }

    // Broker registration and topic metadata may take a few seconds to propagate.
    private static <T> T await(int seconds, Callable<T> attempt) throws Exception {
        long deadline = Math.min(DEADLINE, System.nanoTime() + Duration.ofSeconds(seconds).toNanos());
        while (true) {
            try {
                return attempt.call();
            } catch (ExecutionException | IllegalStateException e) {
                if (System.nanoTime() >= deadline) throw e;
                Thread.sleep(1000);
            }
        }
    }

    private static QuorumInfo check(Admin admin, String clusterId, Map<Integer, String> expected)
            throws Exception {
        var cluster = admin.describeCluster();
        String actualId = cluster.clusterId().get();
        if (!clusterId.equals(actualId)) throw new IllegalArgumentException("集群 ID 不符 " + actualId);
        var brokers = cluster.nodes().get().stream()
                .collect(Collectors.toMap(Node::id, n -> n.host() + ":" + n.port()));
        if (!expected.equals(brokers)) throw new IllegalStateException("Broker 列表不符 " + brokers);
        var quorum = admin.describeMetadataQuorum().quorumInfo().get();
        var voters = quorum.voters().stream().map(QuorumInfo.ReplicaState::replicaId).collect(Collectors.toSet());
        if (!voters.equals(expected.keySet()) || !voters.contains(quorum.leaderId())
                || quorum.highWatermark() < 0 || quorum.voters().stream().anyMatch(v -> v.logEndOffset() < 0)) {
            throw new IllegalStateException("KRaft 仲裁未就绪 " + quorum);
        }
        // Unlike a metadata lookup, this RPC requires a response from each broker.
        var dirs = admin.describeLogDirs(expected.keySet()).allDescriptions().get();
        for (int id : expected.keySet()) {
            var logs = dirs.get(id);
            if (logs == null || logs.isEmpty() || logs.values().stream().anyMatch(log -> log.error() != null)) {
                throw new IllegalStateException("Broker " + id + " 日志目录不可用");
            }
        }
        return quorum;
    }

    private static void messages(Admin admin, String servers, int count) throws Exception {
        String topic = "opskit-probe-" + UUID.randomUUID();
        Map<Integer, List<Integer>> assignment = new LinkedHashMap<>();
        IntStream.range(0, count).forEach(p -> assignment.put(p,
                IntStream.range(0, count).map(i -> (p + i) % count + 1).boxed().toList()));
        var test = new NewTopic(topic, assignment).configs(Map.of("min.insync.replicas", String.valueOf(count)));
        System.out.println("创建临时验收主题 " + topic);
        var id = admin.createTopics(List.of(test)).topicId(topic).get();
        var created = TopicCollection.ofTopicIds(List.of(id));
        try {
            await(25, () -> {
                var partitions = admin.describeTopics(created).allTopicIds().get().get(id).partitions();
                for (var p : partitions) {
                    var replicas = assignment.get(p.partition());
                    var isr = p.isr().stream().map(Node::id).collect(Collectors.toSet());
                    if (p.leader() == null || p.leader().id() != replicas.get(0)
                            || isr.size() != count || !isr.containsAll(replicas)) {
                        throw new IllegalStateException("分区 Leader 或 ISR 未就绪 " + p);
                    }
                }
                if (partitions.size() != count) throw new IllegalStateException("分区数不符");
                return true;
            });
            for (String codec : List.of("lz4", "snappy")) {
                exchange(servers, topic, count, codec);
                System.out.printf("通过 · %s · %d 个分区逐条写入和读回%n", codec, count);
            }
        } finally {
            // Never delete by name, even if a topic with the same name was recreated.
            admin.deleteTopics(created).all().get();
        }
        System.out.printf("通过 · %d 个分区，逐节点担任 Leader · 每分区 ISR %d/%d · acks=all 写入、读回及清理%n",
                count, count, count);
    }

    private static void exchange(String servers, String topic, int count, String codec) throws Exception {
        Map<TopicPartition, Long> offsets = new LinkedHashMap<>();
        String token = UUID.randomUUID().toString();
        try (var producer = new KafkaProducer<>(Map.of("bootstrap.servers", servers, "acks", "all",
                "compression.type", codec, "max.block.ms", 8000, "request.timeout.ms", 5000, "delivery.timeout.ms", 15000),
                new StringSerializer(), new StringSerializer())) {
            for (int p = 0; p < count; p++) {
                if (System.nanoTime() >= DEADLINE) throw new IllegalStateException("消息验收超时");
                var record = new ProducerRecord<String, String>(topic, p, null, token + p);
                offsets.put(new TopicPartition(topic, p), producer.send(record).get().offset());
            }
        }
        // Explicit assignment avoids creating a consumer group or committing offsets.
        try (var consumer = new KafkaConsumer<>(Map.of("bootstrap.servers", servers,
                "enable.auto.commit", false, "allow.auto.create.topics", false, "auto.offset.reset", "none"),
                new StringDeserializer(), new StringDeserializer())) {
            consumer.assign(List.copyOf(offsets.keySet()));
            offsets.forEach(consumer::seek);
            long deadline = Math.min(DEADLINE, System.nanoTime() + Duration.ofSeconds(20).toNanos());
            while (!offsets.isEmpty() && System.nanoTime() < deadline) {
                for (var r : consumer.poll(Duration.ofSeconds(1))) {
                    if ((token + r.partition()).equals(r.value())) {
                        offsets.remove(new TopicPartition(r.topic(), r.partition()), r.offset());
                    }
                }
            }
            if (!offsets.isEmpty()) throw new IllegalStateException("未读回指定消息 " + offsets);
        }
    }
}
