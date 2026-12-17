/* =====================================================================
   ADBMS CCP  -  File 05: MongoDB document model + CRUD for customer reviews
   Covers: Task 5
   DBMS  : MongoDB Community Server 8.x, run with mongosh:
             mongosh --file 05_mongodb_reviews.js
           or paste the sections into the mongosh tab of MongoDB Compass.
   Links : customer_id (1-300) and product_id (1-60) are the same IDs as
           central.customers and central.products in PostgreSQL.
   ===================================================================== */

db = db.getSiblingDB("ecommerce_ccp");
db.reviews.drop();

// ---------------------------------------------------------------------
// 1. Collection with a JSON-schema validator (required vs optional fields)
// ---------------------------------------------------------------------
db.createCollection("reviews", {
  validator: {
    $jsonSchema: {
      bsonType: "object",
      required: ["customer_id", "product_id", "branch_id", "rating", "review_text", "review_date"],
      properties: {
        customer_id: { bsonType: "int", minimum: 1 },
        product_id:  { bsonType: "int", minimum: 1 },
        branch_id:   { bsonType: "int", minimum: 1 },
        rating:      { bsonType: "int", minimum: 1, maximum: 5 },
        review_text: { bsonType: "string", minLength: 5 },
        review_date: { bsonType: "date" },
        verified_purchase: { bsonType: "bool" },          // optional
        tags:        { bsonType: "array", items: { bsonType: "string" } },   // optional
        images:      { bsonType: "array" },               // optional
        helpful_votes: { bsonType: "int", minimum: 0 },   // optional
        seller_reply: {                                   // optional embedded document
          bsonType: "object",
          required: ["text", "replied_on"],
          properties: { text: { bsonType: "string" }, replied_on: { bsonType: "date" } }
        }
      }
    }
  }
});

// ---------------------------------------------------------------------
// 2. Insert 120 realistic reviews (fixed seed -> same data every run)
// ---------------------------------------------------------------------
let seed = 33;
function rnd() { seed = (seed * 16807) % 2147483647; return (seed - 1) / 2147483646; }
function pick(arr) { return arr[Math.floor(rnd() * arr.length)]; }

const textByRating = {
  5: ["Excellent product, exactly as described.", "Fast delivery and great quality, highly recommended!",
      "Very happy with this purchase, worth every rupee.", "Original product, packing was perfect."],
  4: ["Good product, delivery took one extra day.", "Quality is good for the price.",
      "Works well, packaging could be better."],
  3: ["Average product, okay for daily use.", "Not bad, but expected a bit more for this price."],
  2: ["Product quality is poor, colour faded quickly.", "Late delivery and box was damaged."],
  1: ["Very disappointed, item stopped working in a week.", "Wrong item received, refund still pending."]
};
const tagPool = ["value for money", "fast delivery", "original", "good packaging", "late delivery",
                 "damaged box", "battery life", "size issue", "sale purchase"];

const docs = [];
for (let i = 1; i <= 120; i++) {
  const r = rnd();
  const rating = r < 0.40 ? 5 : r < 0.70 ? 4 : r < 0.83 ? 3 : r < 0.92 ? 2 : 1;
  const day = new Date(Date.UTC(2025, 0, 1) + Math.floor(rnd() * 700) * 86400000);
  const doc = {
    customer_id: NumberInt(1 + Math.floor(rnd() * 300)),
    product_id:  NumberInt(1 + Math.floor(rnd() * 60)),
    branch_id:   NumberInt(1 + Math.floor(rnd() * 6)),
    rating:      NumberInt(rating),
    review_text: pick(textByRating[rating]),
    review_date: day,
    verified_purchase: rnd() < 0.85
  };
  // optional fields appear only on some documents (flexible schema)
  if (rnd() < 0.6) doc.tags = [pick(tagPool), pick(tagPool)].filter((t, k, a) => a.indexOf(t) === k);
  if (rnd() < 0.2) doc.images = [{ url: "https://cdn.shop.pk/reviews/" + i + ".jpg", caption: "Customer photo" }];
  if (rnd() < 0.5) doc.helpful_votes = NumberInt(Math.floor(rnd() * 40));
  if (rating <= 2 && rnd() < 0.7)
    doc.seller_reply = { text: "Sorry for the trouble, our team will contact you.",
                         replied_on: new Date(day.getTime() + 2 * 86400000) };
  docs.push(doc);
}
db.reviews.insertMany(docs);
print("Documents inserted: " + db.reviews.countDocuments());

// Indexes for the common look-ups
db.reviews.createIndex({ product_id: 1, review_date: -1 });
db.reviews.createIndex({ customer_id: 1 });
db.reviews.createIndex({ review_text: "text" });

// ---------------------------------------------------------------------
// 3. READ: retrieval and filtering
// ---------------------------------------------------------------------
print("\n--- R1: one full document (shows nested/optional fields)");
printjson(db.reviews.findOne({ seller_reply: { $exists: true } }));

print("\n--- R2: 5-star verified reviews of product 1-10, newest first");
printjson(db.reviews.find(
  { rating: 5, verified_purchase: true, product_id: { $lte: 10 } },
  { _id: 0, customer_id: 1, product_id: 1, rating: 1, review_text: 1, review_date: 1 }
).sort({ review_date: -1 }).limit(5).toArray());

print("\n--- R3: reviews tagged 'late delivery'");
printjson(db.reviews.find({ tags: "late delivery" }, { _id: 0, product_id: 1, rating: 1, tags: 1 }).toArray());

print("\n--- R4: text search for 'refund'");
printjson(db.reviews.find({ $text: { $search: "refund" } }, { _id: 0, customer_id: 1, review_text: 1 }).toArray());

print("\n--- R5: average rating per product (top 5 with at least 3 reviews)");
printjson(db.reviews.aggregate([
  { $group: { _id: "$product_id", avg_rating: { $avg: "$rating" }, reviews: { $sum: 1 } } },
  { $match: { reviews: { $gte: 3 } } },
  { $sort: { avg_rating: -1, reviews: -1 } },
  { $limit: 5 },
  { $project: { _id: 0, product_id: "$_id", reviews: 1, avg_rating: { $round: ["$avg_rating", 2] } } }
]).toArray());

print("\n--- R6: rating distribution");
printjson(db.reviews.aggregate([
  { $group: { _id: "$rating", count: { $sum: 1 } } }, { $sort: { _id: -1 } }
]).toArray());

// ---------------------------------------------------------------------
// 4. UPDATE
// ---------------------------------------------------------------------
print("\n--- U1: seller replies to every 1-star review that has no reply yet");
printjson(db.reviews.updateMany(
  { rating: 1, seller_reply: { $exists: false } },
  { $set: { seller_reply: { text: "We apologise, a replacement has been arranged.", replied_on: new Date() } } }
));

print("\n--- U2: a customer marks one review as helpful (+1 vote)");
const target = db.reviews.findOne({ rating: 5 });
printjson(db.reviews.updateOne({ _id: target._id }, { $inc: { helpful_votes: NumberInt(1) } }));

print("\n--- U3: validator blocks an invalid rating (should print an error)");
try { db.reviews.updateOne({ _id: target._id }, { $set: { rating: NumberInt(9) } }); }
catch (e) { print("Rejected by validator: " + e.message); }

// ---------------------------------------------------------------------
// 5. DELETE
// ---------------------------------------------------------------------
print("\n--- D1: remove unverified reviews written before 1 June 2025 (moderation clean-up)");
printjson(db.reviews.deleteMany({ verified_purchase: false, review_date: { $lt: new Date("2025-06-01") } }));

print("\n--- D2: delete one specific review");
printjson(db.reviews.deleteOne({ _id: target._id }));

print("\nDocuments left: " + db.reviews.countDocuments());
